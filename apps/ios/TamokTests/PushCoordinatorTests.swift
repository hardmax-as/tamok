import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing
import UserNotifications

/// Records what push sends to the host.
final class PushRecordingClient: HostClient {
  enum Call: Equatable {
    case token(String, PushEnvironment)
    case viewing(String?)
    case testPush
  }

  private(set) var calls: [Call] = []
  var testPushError: ConnectionError?

  func subscribe(sessionId _: String) async {}
  func unsubscribe(sessionId _: String) async {}
  func sendText(_: String, sessionId _: String) async throws(ConnectionError) {}
  func sendKey(_: TerminalKey, sessionId _: String) async throws(ConnectionError) {}
  func answer(
    permissionId _: String,
    decision _: PermissionDecision,
    sessionId _: String
  ) async throws(ConnectionError) {}
  func refresh() async {}
  func reconnect() async {}

  func setPushToken(_ token: String, environment: PushEnvironment) async {
    calls.append(.token(token, environment))
  }

  func setViewing(sessionId: String?) async {
    calls.append(.viewing(sessionId))
  }

  func requestTestPush() async throws(ConnectionError) {
    calls.append(.testPush)
    if let testPushError {
      throw testPushError
    }
  }
}

final class FakeNotificationCenter: NotificationAuthorizing {
  var status: UNAuthorizationStatus
  var grants: Bool
  private(set) var requests = 0

  init(status: UNAuthorizationStatus = .notDetermined, grants: Bool = true) {
    self.status = status
    self.grants = grants
  }

  func authorizationStatus() async -> UNAuthorizationStatus {
    status
  }

  func requestAuthorization() async throws -> Bool {
    requests += 1
    status = grants ? .authorized : .denied
    return grants
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushCoordinatorTests {
  struct Harness {
    let push: PushCoordinator
    let center: FakeNotificationCenter
    let registrations: Counter
  }

  final class Counter {
    var value = 0
  }

  func make(status: UNAuthorizationStatus = .notDetermined, grants: Bool = true) -> Harness {
    let center = FakeNotificationCenter(status: status, grants: grants)
    let registrations = Counter()
    let defaults = UserDefaults(suiteName: "tamok-push-tests-\(UUID().uuidString)") ?? .standard
    let push = PushCoordinator(
      center: center,
      defaults: defaults,
      environment: .sandbox,
      registrationEnabled: true,
      registerForRemoteNotifications: { registrations.value += 1 }
    )
    return Harness(push: push, center: center, registrations: registrations)
  }

  func waitFor(_ condition: () -> Bool) async -> Bool {
    for _ in 0 ..< 100 {
      if condition() {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test func launchSkipsRegistrationWithPermissionAlreadyGranted() async {
    let registrations = Counter()
    let push = PushCoordinator(
      center: FakeNotificationCenter(status: .authorized),
      registerForRemoteNotifications: { registrations.value += 1 }
    )
    #expect(!PushRegistration.enabled)
    await push.refreshAuthorization()
    await push.refreshAuthorization()
    #expect(push.authorization == .allowed)
    #expect(registrations.value == 0)
    push.didRegister(deviceToken: Data([1, 2]))
    #expect(push.deviceToken == nil)
  }

  @Test func debugBuildsRegisterInTheSandbox() {
    // The test host is a Debug build, signed with aps-environment = development.
    #expect(PushCoordinator.buildEnvironment == .sandbox)
  }

  @Test func explanationOnlyAfterPairingAndNeverInDemoMode() async {
    let harness = make()
    let push = harness.push
    #expect(!push.shouldExplain(isPaired: true, isDemo: false), "not before the system status is known")
    await push.refreshAuthorization()
    #expect(push.authorization == .notDetermined)
    #expect(!push.shouldExplain(isPaired: false, isDemo: false), "never on first launch, before pairing")
    #expect(!push.shouldExplain(isPaired: true, isDemo: true), "never in demo mode")
    #expect(push.shouldExplain(isPaired: true, isDemo: false))
    #expect(harness.registrations.value == 0, "no registration before permission")

    await push.requestAuthorization()
    #expect(harness.center.requests == 1)
    #expect(push.authorization == .allowed)
    #expect(harness.registrations.value == 1)
    #expect(!push.shouldExplain(isPaired: true, isDemo: false))
  }

  @Test func notNowIsRememberedAndDeniedIsReported() async {
    let harness = make(grants: false)
    await harness.push.refreshAuthorization()
    harness.push.dismissExplanation()
    #expect(!harness.push.shouldExplain(isPaired: true, isDemo: false))
    await harness.push.requestAuthorization()
    #expect(harness.push.authorization == .denied)
    #expect(harness.registrations.value == 0)
    #expect(NotificationSettingsSection.status(.denied) == "Off in iOS Settings")
  }

  @Test func tokenIsSentAsHexWithTheBuildEnvironmentOnEveryConnect() async {
    let push = make(status: .authorized).push
    let first = PushRecordingClient()
    push.hostsChanged(["a": first]) { [] }
    push.didRegister(deviceToken: Data([0xDE, 0xAD, 0xBE, 0xEF]))
    #expect(await waitFor { first.calls.contains(.token("deadbeef", .sandbox)) })

    // A machine paired next to it (TAM-55) gets the same token and the viewing state at once; the first one is not
    // told again.
    let second = PushRecordingClient()
    let before = first.calls.count
    push.hostsChanged(["a": first, "b": second]) { [] }
    #expect(await waitFor { second.calls == [.token("deadbeef", .sandbox), .viewing(nil)] })
    #expect(first.calls.count == before)

    // The same token again is not re-sent.
    push.didRegister(deviceToken: Data([0xDE, 0xAD, 0xBE, 0xEF]))
    try? await Task.sleep(for: .milliseconds(30))
    #expect(second.calls.count(where: { $0 == .token("deadbeef", .sandbox) }) == 1)
  }

  @Test func viewingFollowsTheScreenAndTheAppState() async {
    let push = make().push
    let client = PushRecordingClient()
    push.hostsChanged(["h": client]) { [] }
    push.setOnScreen("h/zmx:a")
    push.setActive(false)
    push.setActive(true)
    push.setOnScreen(nil)
    #expect(await waitFor { client.calls.count == 5 })
    #expect(client.calls == [.viewing(nil), .viewing("zmx:a"), .viewing(nil), .viewing("zmx:a"), .viewing(nil)])
  }

  @Test func onlyTheMachineThatOwnsTheOpenSessionIsToldItIsOnScreen() async {
    let push = make().push
    let laptop = PushRecordingClient()
    let mini = PushRecordingClient()
    push.hostsChanged(["mbp": laptop, "mini": mini]) { [] }
    push.setOnScreen("mini/fixture:auth")
    #expect(await waitFor { mini.calls.last == .viewing("fixture:auth") })
    #expect(await waitFor { laptop.calls.count == 2 })
    #expect(laptop.calls == [.viewing(nil), .viewing(nil)], "the laptop knows a session with the same id")
  }

  @Test func foregroundPushForTheOpenSessionIsSuppressed() {
    let push = make().push
    let open = PushReference.forSession("zmx:a")
    let other = PushReference.forSession("zmx:b")
    push.hostsChanged([:]) {
      [PushRoutingHost(id: "h", names: ["mac"], pushKeyId: nil, sessionIds: ["zmx:a", "zmx:b"])]
    }
    #expect(push.presentationOptions(target: PushTarget(reference: open)) == [.banner, .list, .sound])
    push.setOnScreen("h/zmx:a")
    #expect(push.presentationOptions(target: PushTarget(reference: open)) == [])
    #expect(push.presentationOptions(target: PushTarget(reference: other)) == [.banner, .list, .sound])
    #expect(push.presentationOptions(target: nil) == [.banner, .list, .sound], "test pushes always show")
    push.setActive(false)
    #expect(push.presentationOptions(target: PushTarget(reference: open)) == [.banner, .list, .sound])
  }

  @Test func aPushFromTheOtherMachineWithTheSameSessionIdStillShows() {
    let push = make().push
    let key = String(repeating: "b", count: 16)
    push.hostsChanged([:]) {
      [
        PushRoutingHost(id: "mbp", names: ["MacBook Pro"], pushKeyId: nil, sessionIds: ["fixture:auth"]),
        PushRoutingHost(id: "mini", names: ["Mac mini"], pushKeyId: key, sessionIds: ["fixture:auth"]),
      ]
    }
    push.setOnScreen("mbp/fixture:auth")
    let fromMini = PushTarget(reference: PushReference.forSession("fixture:auth"), keyId: key)
    #expect(push.presentationOptions(target: fromMini) == [.banner, .list, .sound])
    let focus = PushReference.focus(pairingKeyID: key, sessionReference: fromMini.reference)
    let relay = PushPayloadReader.target(in: [
      "aps": ["filter-criteria": focus],
      "tamok": ["session": fromMini.reference],
    ])
    #expect(push.presentationOptions(target: relay) == [.banner, .list, .sound])
    push.didOpen(target: relay)
    #expect(push.pendingTarget?.focus == focus)

    push.setOnScreen("mini/fixture:auth")
    #expect(push.presentationOptions(target: fromMini) == [])
  }

  @Test func aTappedPushBecomesAPendingTarget() {
    let push = make().push
    push.didOpen(reference: nil)
    #expect(push.pendingTarget == nil, "a test push opens the inbox")
    push.didOpen(reference: "zmx:raw-id")
    #expect(push.pendingTarget == nil, "only well-formed references")
    let reference = PushReference.forSession("zmx:a")
    push.didOpen(target: PushTarget(reference: reference, hostName: "Mac mini"))
    #expect(push.pendingTarget == PushTarget(reference: reference, hostName: "Mac mini"))
  }

  @Test func notificationReportsTheHostAnswer() async {
    let push = make(status: .authorized).push
    let client = PushRecordingClient()
    push.hostsChanged(["h": client]) { [] }
    await push.sendTestNotification()
    #expect(push.testResult == "Sent. It should arrive within a few seconds.")
    let refusal = ConnectionError.server(WireError(code: .notSupported, message: "Push is off on this host."))
    client.testPushError = refusal
    await push.sendTestNotification()
    #expect(push.testResult == refusal.message)
    #expect(client.calls.count(where: { $0 == .testPush }) == 2)
  }
}
