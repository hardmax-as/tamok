import Foundation
import Observation
import TamokClient
import TamokProtocol
import UIKit
import UserNotifications

enum PushRegistration {
  static let enabled = !ProcessInfo.processInfo.arguments.contains("-TamokDisablePushRegistration")
}

/// What `AppModel` tells push about the machines (TAM-55).
protocol PushRegistering {
  /// The machines changed: one client per machine id (paired or demo), and how to read every machine's sessions
  /// for push routing.
  func hostsChanged(_ clients: [String: any HostClient], routing: @escaping () -> [PushRoutingHost])
}

struct NoPushRegistration: PushRegistering {
  func hostsChanged(_: [String: any HostClient], routing _: @escaping () -> [PushRoutingHost]) {}
}

/// The notification permission and settings calls push needs, so tests can swap in a fake.
protocol NotificationAuthorizing {
  func authorizationStatus() async -> UNAuthorizationStatus
  func requestAuthorization() async throws -> Bool
}

struct SystemNotificationCenter: NotificationAuthorizing {
  func authorizationStatus() async -> UNAuthorizationStatus {
    await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
  }

  func requestAuthorization() async throws -> Bool {
    try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
  }
}

/// Push on the phone (TAM-9, TAM-20):
/// - asks for permission only after pairing, behind a short explanation, never on first launch or in
///   demo mode;
/// - registers for remote notifications and sends the same token, with the build's APNs environment, to every
///   paired machine on every connect (through `HostConnection`, which re-sends it after reconnects);
/// - tells the machine that owns the session on screen which one it is (`viewing`), the others nothing, and shows
///   no banner for a push about it;
/// - turns a tapped notification into a pending push target that the inbox resolves across every machine.
@Observable
final class PushCoordinator: PushRegistering {
  enum Authorization: Equatable {
    /// Not read from the system yet.
    case unknown
    case notDetermined
    case denied
    case allowed
  }

  static let explanationDismissedKey = "TamokPushExplanationDismissed"

  /// The APNs environment this build's `aps-environment` entitlement registers in: Debug builds are
  /// signed with `development` (sandbox), Release/TestFlight with `production`
  /// (apps/ios/Config/Tamok-*.entitlements). Decided at build time, never guessed at runtime.
  static var buildEnvironment: PushEnvironment {
    #if DEBUG
      .sandbox
    #else
      .production
    #endif
  }

  private(set) var authorization: Authorization = .unknown
  private(set) var deviceToken: String?
  private(set) var registrationFailed = false
  private(set) var explanationDismissed: Bool
  /// The session of a tapped notification, until the inbox has opened it (or given up).
  var pendingTarget: PushTarget?
  var actionReview: NotificationReview?
  var actionError: String?
  /// The session shown in the inbox's navigation stack (a `HostSessionKey`), whether or not the app is active.
  private(set) var onScreenSessionId: String?
  private(set) var isActive = true
  private(set) var isSendingTest = false
  private(set) var testResult: String?

  let environment: PushEnvironment
  /// One client per machine id.
  private var clients: [String: any HostClient] = [:]
  private var routingHosts: () -> [PushRoutingHost] = { [] }
  private let center: any NotificationAuthorizing
  /// Delivered alerts, for removing the ones whose session no longer needs the user (`DeliveredPushCleanup`).
  let deliveredNotifications: any DeliveredNotificationsManaging
  private let defaults: UserDefaults
  private let registrationEnabled: Bool
  private let registerForRemoteNotifications: () -> Void
  #if DEBUG
    /// UI tests: `-TamokSimulatedPushAfterOpen <PushReference>` acts as if that push was tapped once a session is
    /// open and the test posts `SimulatedPushTrigger.name`, to check that a push while inside a session replaces
    /// it (TAM-41). The test decides when, after it has seen the first session (TAM-52: no timer to race).
    private var simulatedPushAfterOpen: String?
  #endif

  init(
    center: any NotificationAuthorizing = SystemNotificationCenter(),
    deliveredNotifications: any DeliveredNotificationsManaging = SystemDeliveredNotifications(),
    defaults: UserDefaults = .standard,
    environment: PushEnvironment = PushCoordinator.buildEnvironment,
    registrationEnabled: Bool = PushRegistration.enabled,
    registerForRemoteNotifications: @escaping () -> Void = { UIApplication.shared.registerForRemoteNotifications() }
  ) {
    self.center = center
    self.deliveredNotifications = deliveredNotifications
    self.defaults = defaults
    self.environment = environment
    self.registrationEnabled = registrationEnabled
    self.registerForRemoteNotifications = registerForRemoteNotifications
    explanationDismissed = defaults.bool(forKey: Self.explanationDismissedKey)
    #if DEBUG
      // UI tests: `-TamokShowPushExplanation YES` shows the explanation again (see RootView).
      if defaults.bool(forKey: "TamokShowPushExplanation") {
        explanationDismissed = false
      }
      simulatedPushAfterOpen = defaults.string(forKey: "TamokSimulatedPushAfterOpen")
    #endif
  }

  /// The session on screen while the app is active, else nothing.
  var viewingSessionId: String? {
    isActive ? onScreenSessionId : nil
  }

  /// What one machine is told: its own session on screen, or nothing (another machine's session, or none).
  func viewing(forHost hostId: String) -> String? {
    guard let key = viewingSessionId.flatMap({ HostSessionKey($0) }), key.hostId == hostId else { return nil }
    return key.sessionId
  }

  // MARK: - Permission

  /// The explanation shows once a Mac is paired (not in demo mode) and the system has not asked yet.
  func shouldExplain(isPaired: Bool, isDemo: Bool) -> Bool {
    isPaired && !isDemo && authorization == .notDetermined && !explanationDismissed
  }

  /// Reads the permission from the system; registers for remote notifications when allowed (Apple
  /// recommends registering on every launch; the token can change).
  func refreshAuthorization() async {
    authorization = switch await center.authorizationStatus() {
    case .notDetermined: .notDetermined
    case .denied: .denied
    case .authorized, .provisional, .ephemeral: .allowed
    @unknown default: .denied
    }
    if registrationEnabled, authorization == .allowed {
      registerForRemoteNotifications()
    }
  }

  /// "Allow notifications" on the explanation, or "Turn on" in Settings: the system prompt.
  func requestAuthorization() async {
    dismissExplanation()
    _ = try? await center.requestAuthorization()
    await refreshAuthorization()
  }

  func dismissExplanation() {
    explanationDismissed = true
    defaults.set(true, forKey: Self.explanationDismissedKey)
  }

  // MARK: - Token and connection

  func hostsChanged(_ clients: [String: any HostClient], routing: @escaping () -> [PushRoutingHost]) {
    let added = clients.filter { id, client in self.clients[id] !== client }
    self.clients = clients
    routingHosts = routing
    let token = deviceToken
    let environment = environment
    for (id, client) in added {
      let viewing = viewing(forHost: id)
      // `Task.immediate` reaches the connection in call order, so the host never ends up with a stale
      // `viewing` value.
      Task.immediate {
        if let token {
          await client.setPushToken(token, environment: environment)
        }
        await client.setViewing(sessionId: viewing)
      }
    }
  }

  func didRegister(deviceToken data: Data) {
    guard registrationEnabled else { return }
    let token = PushToken.hex(data)
    registrationFailed = false
    guard token != deviceToken else {
      return
    }
    deviceToken = token
    let environment = environment
    // Every machine gets the same token: each one pushes to this phone on its own.
    for client in clients.values {
      Task.immediate { await client.setPushToken(token, environment: environment) }
    }
  }

  func didFailToRegister() {
    guard registrationEnabled else { return }
    registrationFailed = true
  }

  // MARK: - What is on screen

  func setOnScreen(_ sessionId: String?) {
    onScreenSessionId = sessionId
    reportViewing()
    #if DEBUG
      if sessionId != nil, let reference = simulatedPushAfterOpen {
        simulatedPushAfterOpen = nil
        SimulatedPushTrigger.observe { [weak self] in self?.didOpen(reference: reference) }
      }
    #endif
  }

  func setActive(_ active: Bool) {
    isActive = active
    reportViewing()
  }

  private func reportViewing() {
    for (id, client) in clients {
      let viewing = viewing(forHost: id)
      Task.immediate { await client.setViewing(sessionId: viewing) }
    }
  }

  // MARK: - Notifications

  /// `willPresent`: nothing for a push about the session on screen (on its machine), a banner for anything else.
  /// `target` comes from the push's `tamok` object (`PushPayloadReader.target`), nil for a test push.
  func presentationOptions(target: PushTarget?) -> UNNotificationPresentationOptions {
    let viewing: HostSessionKey? = viewingSessionId.flatMap { HostSessionKey($0) }
    return switch PushRouting.presentation(target: target, viewing: viewing, hosts: routingHosts()) {
    case .none: []
    case .banner: [.banner, .list, .sound]
    }
  }

  /// A notification was tapped (cold or warm launch). The inbox opens the session once a machine knows it.
  func didOpen(target: PushTarget?) {
    if let target, PushReference.isValid(target.reference) {
      pendingTarget = target
    }
  }

  func didOpen(reference: String?) {
    didOpen(target: reference.map { PushTarget(reference: $0) })
  }

  /// Every machine's sessions, for resolving a tapped push.
  func currentRoutingHosts() -> [PushRoutingHost] {
    routingHosts()
  }

  // MARK: - Test notification

  /// Settings → Send test notification: the first machine (or `hostId`'s) sends one generic push to this phone.
  func sendTestNotification(hostId: String? = nil) async {
    guard let client = hostId.flatMap({ clients[$0] }) ?? clients.sorted(by: { $0.key < $1.key }).first?.value,
          !isSendingTest
    else {
      return
    }
    isSendingTest = true
    defer { isSendingTest = false }
    do {
      try await client.requestTestPush()
      testResult = "Sent. It should arrive within a few seconds."
    } catch {
      testResult = error.message
    }
  }
}
