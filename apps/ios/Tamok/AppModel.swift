import Foundation
import Observation
import TamokClient
import TamokProtocol
import UIKit

/// The app's top-level state: the paired machines (TAM-55) or the demo, each with its own live store and
/// connection, and the onboarding.
@Observable
final class AppModel {
  enum Phase: Equatable {
    case welcome
    case connected
  }

  static let demoDefaultsKey = "TamokDemo"
  /// Seconds after which the demo laptop drops off (`-TamokDemoDropAfter 4`), for UI tests and screenshots of
  /// the dropped-host pill. Unset: the demo never drops.
  static let demoDropAfterKey = "TamokDemoDropAfter"
  /// Demo machines with no agents running (`-TamokDemoEmpty YES`), for the empty-inbox screenshots.
  static let demoEmptyKey = "TamokDemoEmpty"
  #if DEBUG
    /// Lets UI tests trigger the demo laptop drop after confirming its live state.
    static let demoDropOnDemandKey = "TamokDemoDropOnDemand"
    /// A working demo session with one message waiting in its queue (`-TamokDemoQueued demo-notes`, TAM-184).
    static let demoQueuedKey = "TamokDemoQueued"
    /// `-TamokDemoTranscriptError demo-notes`: that chat first gets "could not load", then its transcript on Retry.
    static let demoTranscriptErrorKey = "TamokDemoTranscriptError"
    /// `-TamokDemoLongTranscript demo-notes`: that chat gets a long history for "Load earlier messages".
    static let demoLongTranscriptKey = "TamokDemoLongTranscript"
  #endif
  /// UI tests (Debug): `-TamokOnboarding YES` starts the onboarding at launch whatever is stored.
  static let forceOnboardingKey = "TamokOnboarding"

  private(set) var phase: Phase = .welcome
  /// The machines on screen, in pairing order: the paired ones, or the two demo machines while the demo is on.
  private(set) var hosts: [HostLink] = []
  /// Every pairing, kept while the demo is on.
  private(set) var records: [HostRecord] = []
  private(set) var isDemo = false
  private(set) var isPairing = false
  var pairingError: String?
  /// The first-launch onboarding (TAM-50) is on screen: shown while no machine is paired and the demo is off,
  /// and kept through its last steps after pairing, until the user taps Done. "Pair another machine" shows it
  /// again from the install step.
  private(set) var isOnboarding = false
  private(set) var onboardingStart: OnboardingStep = .welcome
  /// The machine the onboarding's last steps set up: the one just paired.
  private(set) var onboardingHostId: String?

  let activities = MachineActivities()
  let hostStore: any HostRecordStoring
  let legacyStore: any CredentialStoring
  let announcements: AnnouncementHistory
  let defaults: UserDefaults
  let pairing: PairingClient
  /// Push preview keys (TAM-30), one per machine, in the Keychain group the Notification Service Extension reads.
  let pushKeys: (any PushPreviewKeyStoring)?
  /// Registers this phone with the push relay for machines that push through it (TAM-147).
  let relayRegistrar: PushRelayRegistrar
  let push: any PushRegistering
  /// The app's own version: the notice in the inbox, and the write gate every paired machine shares.
  let updates: AppUpdates

  /// `credentialStore` holds the single pairing from before TAM-55; it is migrated into `hostStore` once.
  init(
    credentialStore: any CredentialStoring = KeychainCredentialStore(),
    hostStore: any HostRecordStoring = KeychainHostRecordStore(),
    defaults: UserDefaults = .standard,
    pairing: PairingClient = PairingClient(),
    pushKeys: (any PushPreviewKeyStoring)? = KeychainPushPreviewKeyStore.fromBundle(),
    push: any PushRegistering = NoPushRegistration(),
    relayRegistrar: PushRelayRegistrar = PushRelayRegistrar(),
    updates: AppUpdates? = nil
  ) {
    self.updates = updates ?? AppUpdates(defaults: defaults)
    self.relayRegistrar = relayRegistrar
    legacyStore = credentialStore
    self.hostStore = hostStore
    self.defaults = defaults
    self.pairing = pairing
    self.pushKeys = pushKeys
    self.push = push
    let migration = HostRecordMigration.run(legacy: credentialStore, records: hostStore, pushKeys: pushKeys)
    // Both pairing and demo mode persist this choice. Keychain credentials alone can survive a reinstall.
    let savedDemo = Bundle.main.bundleIdentifier
      .flatMap { defaults.persistentDomain(forName: $0) }?[Self.demoDefaultsKey]
    announcements = AnnouncementHistory(
      defaults: defaults,
      returningUser: savedDemo != nil
    )
    if let id = migration.migratedHostId {
      Self.movePins(to: id, in: defaults)
    }
    records = migration.records
    if Self.forcesOnboarding(defaults) {
      isOnboarding = true
    } else if defaults.bool(forKey: Self.demoDefaultsKey) {
      startDemo()
    } else if !records.isEmpty {
      connectAll()
    } else {
      isOnboarding = true
    }
  }

  private static func forcesOnboarding(_ defaults: UserDefaults) -> Bool {
    #if DEBUG
      defaults.bool(forKey: forceOnboardingKey)
    #else
      false
    #endif
  }

  /// Pins from before TAM-55 were plain session ids of the one paired machine.
  static func movePins(to hostId: String, in defaults: UserDefaults) {
    let stored = defaults.string(forKey: InboxStorageKey.pinned) ?? ""
    guard !stored.isEmpty else { return }
    defaults.set(HostSessionKey.namespaced(storedSet: stored, hostId: hostId), forKey: InboxStorageKey.pinned)
  }

  // MARK: - Reading

  /// What the inbox says about the app's own version. The demo has no Mac to keep up with.
  var updateNotice: AppUpdateNotice? {
    isDemo && !updates.isSimulated ? nil : updates.notice
  }

  var isPaired: Bool {
    !records.isEmpty
  }

  func host(id: String) -> HostLink? {
    hosts.first { $0.id == id }
  }

  /// The machine and plain session id behind an inbox key (`HostSessionKey`).
  func resolve(_ key: String) -> (host: HostLink, sessionId: String)? {
    guard let parsed = HostSessionKey(key), let host = host(id: parsed.hostId) else { return nil }
    return (host, parsed.sessionId)
  }

  /// The machine the onboarding's notification and tools steps talk to.
  var onboardingHost: HostLink? {
    onboardingHostId.flatMap(host(id:)) ?? hosts.first
  }

  /// "Alex's MacBook Pro" with one machine, "your machines" with several.
  var hostName: String {
    hosts.count == 1 ? hosts[0].name : (hosts.isEmpty ? "Host" : "your machines")
  }

  // MARK: - Onboarding (TAM-50)

  /// Done on the last step: the inbox takes over.
  func finishOnboarding() {
    isOnboarding = false
    onboardingStart = .welcome
  }

  /// Settings → "Pair another machine": the onboarding from the install step. The new machine is added.
  func pairAnotherMachine() {
    onboardingStart = .install
    isOnboarding = true
  }

  /// Leaves a "Pair another machine" onboarding before pairing; every machine stays paired.
  func cancelOnboarding() {
    guard isPaired || isDemo else { return }
    finishOnboarding()
  }

  // MARK: - Demo

  /// Two simulated machines (TAM-55). `keepOnboarding`: the onboarding's own demo (UI tests) goes on to its next
  /// step instead of the inbox.
  func startDemo(keepOnboarding: Bool = false) {
    if !keepOnboarding {
      isOnboarding = false
    }
    stopAll()
    let dropAfter = defaults.double(forKey: Self.demoDropAfterKey)
    let empty = defaults.bool(forKey: Self.demoEmptyKey)
    #if DEBUG
      let dropOnDemand = defaults.bool(forKey: Self.demoDropOnDemandKey)
      var laptopDemoHost: DemoHost?
    #else
      let dropOnDemand = false
    #endif
    hosts = DemoProfile.allCases.map { profile in
      let host = DemoHost(
        receiptDelay: defaults.bool(forKey: "TamokSlowDemoReceipt") ? .seconds(7) : nil,
        dropAfter: profile == .laptop && !dropOnDemand && dropAfter > 0
          ? .milliseconds(Int(dropAfter * 1000)) : nil,
        empty: empty, profile: profile
      )
      #if DEBUG
        if profile == .laptop {
          laptopDemoHost = host
          if let failing = defaults.string(forKey: Self.demoTranscriptErrorKey) {
            Task { await host.makeTranscriptUnavailable(failing) }
          }
          if let long = defaults.string(forKey: Self.demoLongTranscriptKey) {
            Task { await host.makeLongTranscript(long) }
          }
        }
      #endif
      let store = updates.isSimulated ? HostStore(writeGate: updates.gate) : HostStore()
      let connection = HostConnection(store: store, deviceId: "demo-device", makeTransport: host.transportFactory())
      return HostLink(id: profile.hostId, record: nil, demoProfile: profile, store: store, connection: connection)
    }
    #if DEBUG
      if dropOnDemand, let laptopDemoHost {
        DemoHostDropTrigger.observe { Task { await laptopDemoHost.dropForTesting() } }
      }
      if let queued = defaults.string(forKey: Self.demoQueuedKey), let laptopDemoHost {
        Task { await laptopDemoHost.queueDemoMessage(on: queued) }
      }
    #endif
    hosts.forEach { $0.start() }
    onboardingHostId = hosts.first?.id
    isDemo = true
    defaults.set(true, forKey: Self.demoDefaultsKey)
    phase = .connected
    hostsChanged()
  }

  func stopDemo() {
    defaults.set(false, forKey: Self.demoDefaultsKey)
    isDemo = false
    if isPaired {
      connectAll()
    } else {
      stopAll()
      phase = .welcome
      onboardingStart = .welcome
      isOnboarding = true
    }
  }

  // MARK: - Lifecycle

  /// The app became `.active`: pure `.inactive -> .active` blips leave live sockets untouched; returning
  /// from `.background` verifies sockets with in-flight work instead of tearing them down.
  func sceneBecameActive(fromBackground: Bool = true) async {
    await withTaskGroup(of: Void.self) { group in
      for host in hosts {
        let client = host.client
        group.addTask { await client.ensureConnectedAfterForeground(fromBackground: fromBackground) }
      }
    }
  }

  /// Retry for every machine, with an answer on screen for each (`ConnectionRetry`).
  func retryAll() {
    hosts.forEach { $0.retry.tap() }
  }

  /// Pull to refresh: every machine reconnects and sends a full snapshot, side by side.
  func refreshAll() async {
    await withTaskGroup(of: Void.self) { group in
      for host in hosts {
        let client = host.client
        group.addTask { await client.refresh() }
      }
    }
  }

  /// One connection per paired machine, each with its own reconnect and backoff.
  func connectAll() {
    stopAll()
    hosts = records.map(makeLink)
    hosts.forEach { $0.start() }
    phase = hosts.isEmpty ? .welcome : .connected
    hostsChanged()
  }

  func makeLink(_ record: HostRecord) -> HostLink {
    let store = HostStore(writeGate: updates.gate)
    let endpoint = record.endpoint
    let token = record.token
    let hostId = record.id
    let pushKeys = pushKeys
    var configuration = HostConnection.Configuration()
    configuration.wantsGroups = true
    configuration.wantsResources = true
    let connection = HostConnection(
      store: store,
      deviceId: record.deviceId,
      wantsAgentMarks: true,
      configuration: configuration,
      pathUpdates: HostNetworkPath.systemUpdates,
      onPushKey: { [weak self] key in
        try? pushKeys?.save(key)
        await self?.didReceivePushKey(key, hostId: hostId)
      },
      onPushRoute: { [weak self] route, token, environment in
        await self?.resolvePushRoute(hostId: hostId, route: route, token: token, environment: environment)
      },
      makeTransport: { WebSocketTransport(endpoint: endpoint, token: token) }
    )
    return HostLink(id: record.id, record: record, demoProfile: nil, store: store, connection: connection)
  }
}

extension AppModel {
  /// Stops every connection; nothing from one machine (or the demo) stays on screen for another.
  func stopAll() {
    hosts.forEach { $0.stop() }
    hosts = []
    hostsChanged()
  }
}

// Setters for AppModel+Hosts.swift: the state stays read-only outside the model.

extension AppModel {
  func setPairing(_ value: Bool) {
    isPairing = value
  }

  func setRecords(_ value: [HostRecord]) {
    records = value
  }

  func setHosts(_ value: [HostLink]) {
    hosts = value
  }

  func setDemo(_ value: Bool) {
    isDemo = value
  }

  func setPhase(_ value: Phase) {
    phase = value
  }

  func setOnboardingHost(_ id: String?) {
    onboardingHostId = id
  }

  /// No machine left: the welcome screen, and the onboarding from the start unless `show` is false.
  func showOnboardingAgain(_ show: Bool) {
    phase = .welcome
    onboardingStart = .welcome
    onboardingHostId = nil
    isOnboarding = show
  }

  /// Tells push which clients to register with, after any change to the machines.
  func hostsChanged() {
    var clients: [String: any HostClient] = [:]
    for host in hosts {
      clients[host.id] = host.client
    }
    push.hostsChanged(clients) { [weak self] in self?.hosts.map(\.routingHost) ?? [] }
  }
}
