import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-20 and the rest of TAM-9's host side: opt-in done pushes, no push for a session a phone shows,
/// and the per-device test push. Every push goes to `FakePushTransport`; no real APNs key is read.
@Suite(.timeLimit(.minutes(5)))
struct PushDoneAndPresenceTests {
  struct Harness {
    let notifier: PushNotifier
    let transport: FakePushTransport
    let device: String
  }

  func makeNotifier(
    clock: TestClock,
    pushDone: Bool = true,
    presence: SessionPresence = SessionPresence()
  ) async throws -> Harness {
    let (store, device) = try await PushFixtures.store()
    let transport = FakePushTransport()
    let notifier = PushNotifier(
      hostName: "example-mac",
      sender: PushSender(devices: store, client: PushFixtures.client(transport, clock: clock)),
      pushDone: pushDone,
      isViewed: { await presence.isViewed($0) },
      now: { clock.now },
      log: { _ in }
    )
    return Harness(notifier: notifier, transport: transport, device: device)
  }

  func alerts(_ transport: FakePushTransport) -> [[String: String]] {
    transport.requests.compactMap { request in
      let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]
      return (json?["aps"] as? [String: Any])?["alert"] as? [String: String]
    }
  }

  @Test func transitionRules() {
    let rule = { (from: SessionState?, to: SessionState, worked: TimeInterval?, done: Bool) in
      PushNotifier.transition(from: from, to: to, workedFor: worked, pushDone: done)
    }
    #expect(rule(.working, .idle, 10, true) == .done)
    #expect(rule(.working, .idle, 9.9, true) == nil, "under 10 s of work is not worth a buzz")
    #expect(rule(.working, .idle, 60, false) == nil, "done pushes are opt-in")
    #expect(rule(.working, .done, 60, true) == .done, "working → done notifies like working → idle")
    #expect(rule(.working, .done, 9.9, true) == nil, "under 10 s of work is not worth a buzz")
    #expect(rule(.working, .done, 60, false) == nil, "done pushes are opt-in")
    #expect(rule(.done, .done, 60, true) == nil)
    #expect(rule(.idle, .idle, 60, true) == nil)
    #expect(rule(nil, .idle, nil, true) == nil)
    #expect(rule(.working, .needsYou(reason: .permission), 1, false) == .needsYou)
    #expect(rule(.needsYou(reason: .permission), .needsYou(reason: .question), nil, false) == nil)
    #expect(rule(.needsYou(reason: .permission), .failed, nil, false) == .failed)
    #expect(rule(nil, .failed, nil, false) == .failed)
  }

  @Test func donePushAfterTenSecondsOfWork() async throws {
    let clock = TestClock()
    let harness = try await makeNotifier(clock: clock)
    let (notifier, transport) = (harness.notifier, harness.transport)
    let session = { (id: String, state: SessionState) in PushFixtures.session(id, state) }
    await notifier.handle(.snapshot(seq: 0, sessions: [session("a", .working)]))
    clock.advance(5)
    // Work already under way at the snapshot counts from the snapshot: 5 s is not enough.
    #expect(await notifier.handle(.sessionUpdated(seq: 1, session: session("a", .idle))) == nil)
    await notifier.handle(.sessionUpdated(seq: 2, session: session("b", .working)))
    clock.advance(4)
    await notifier.handle(.sessionUpdated(seq: 3, session: session("b", .working))) // still the same stretch
    clock.advance(7)
    #expect(await notifier.handle(.sessionUpdated(seq: 4, session: session("b", .idle))) == .done)
    #expect(alerts(transport) == [["title": "Claude is done", "body": "on example-mac"]])
    #expect(transport.requests.first?.headers["apns-collapse-id"] == PushReference.forSession("b"))

    // Same rate limit as every other push: once per session per 10 minutes.
    await notifier.handle(.sessionUpdated(seq: 5, session: session("b", .working)))
    clock.advance(20)
    #expect(await notifier.handle(.sessionUpdated(seq: 6, session: session("b", .idle))) == nil)
    #expect(transport.requests.count == 1)
  }

  @Test func donePushesStayOffByDefault() async throws {
    let clock = TestClock()
    let harness = try await makeNotifier(clock: clock, pushDone: false)
    let (notifier, transport) = (harness.notifier, harness.transport)
    await notifier.handle(.snapshot(seq: 0, sessions: []))
    await notifier.handle(.sessionUpdated(seq: 1, session: PushFixtures.session("a", .working)))
    clock.advance(120)
    #expect(await notifier.handle(.sessionUpdated(seq: 2, session: PushFixtures.session("a", .idle))) == nil)
    #expect(transport.requests.isEmpty)
  }

  @Test func noPushForASessionAPhoneIsShowing() async throws {
    let clock = TestClock()
    let presence = SessionPresence()
    let harness = try await makeNotifier(clock: clock, presence: presence)
    let (notifier, transport) = (harness.notifier, harness.transport)
    let phone = UUID()
    let session = { (id: String, state: SessionState) in PushFixtures.session(id, state) }
    await notifier.handle(.snapshot(seq: 0, sessions: [session("a", .working), session("b", .working)]))

    await presence.set(connection: phone, sessionID: "a")
    #expect(await notifier.handle(.sessionUpdated(seq: 1, session: session("a", .needsYou(reason: .permission))))
      == nil)
    #expect(await notifier.handle(.sessionUpdated(seq: 2, session: session("b", .failed))) == .failed)

    // A skipped push does not use up the rate limit: the next transition pushes once nobody looks.
    await presence.set(connection: phone, sessionID: nil)
    await notifier.handle(.sessionUpdated(seq: 3, session: session("a", .working)))
    #expect(await notifier.handle(.sessionUpdated(seq: 4, session: session("a", .needsYou(reason: .question))))
      == .needsYou)

    // A connection that goes away stops suppressing.
    await presence.set(connection: phone, sessionID: "b")
    #expect(await presence.isViewed("b"))
    await presence.remove(connection: phone)
    #expect(await !presence.isViewed("b"))
    #expect(transport.requests.map { $0.headers["apns-collapse-id"] } == ["b", "a"].map(PushReference.forSession))
  }

  @Test func desktopLeaseSuppressesOnlyTheFocusedSessionUntilExpiry() async throws {
    let clock = TestClock()
    let start = ContinuousClock.now
    let epoch = clock.now
    let presence = SessionPresence { start + .seconds(clock.now.timeIntervalSince(epoch)) }
    let harness = try await makeNotifier(clock: clock, presence: presence)
    let connection = UUID()
    await presence.report(device: "mac", connection: connection, sessionID: nil, focusedTerminal: "a")
    await harness.notifier.handle(.snapshot(seq: 0, sessions: [
      PushFixtures.session("a", .working), PushFixtures.session("b", .working),
    ]))
    clock.advance(10)
    await presence.report(device: "mac", connection: connection, sessionID: nil, focusedTerminal: "a")
    clock.advance(19)
    #expect(await harness.notifier.handle(.sessionUpdated(seq: 1, session: PushFixtures.session("a", .failed))) == nil)
    let failedB = PushFixtures.session("b", .failed)
    #expect(await harness.notifier.handle(.sessionUpdated(seq: 2, session: failedB)) == .failed)
    clock.advance(1)
    await harness.notifier.handle(.sessionUpdated(seq: 3, session: PushFixtures.session("a", .working)))
    let failedA = PushFixtures.session("a", .failed)
    #expect(await harness.notifier.handle(.sessionUpdated(seq: 4, session: failedA)) == .failed)
    let targets = harness.transport.requests.map { $0.headers["apns-collapse-id"] }
    #expect(targets == ["b", "a"].map(PushReference.forSession))
  }

  @Test func replacementAndDisconnectClearOnlyTheOwningDesktop() async {
    let presence = SessionPresence()
    let first = UUID()
    let second = UUID()
    let other = UUID()
    await presence.report(device: "mac", connection: first, sessionID: nil, focusedTerminal: "a")
    await presence.report(device: "mac", connection: second, sessionID: nil, focusedTerminal: "b")
    #expect(await !presence.isViewed("a"))
    await presence.remove(connection: first)
    #expect(await presence.isViewed("b"))
    await presence.report(device: "other", connection: other, sessionID: nil, focusedTerminal: "b")
    await presence.report(device: "mac", connection: second, sessionID: nil, focusedTerminal: nil)
    #expect(await presence.isViewed("b"))
    await presence.remove(connection: other)
    #expect(await !presence.isViewed("b"))
  }

  @Test func aTestPushGoesToOneDeviceAndIsRateLimited() async throws {
    let clock = TestClock()
    let harness = try await makeNotifier(clock: clock)
    let (notifier, transport, device) = (harness.notifier, harness.transport, harness.device)
    #expect(await notifier.sendTest(toDevice: device) == nil)
    #expect(alerts(transport) == [["title": "Tamok test", "body": "from example-mac"]])
    #expect(transport.requests.first?.headers["apns-collapse-id"] == nil)

    #expect(await notifier.sendTest(toDevice: device)?.code == .rateLimited)
    clock.advance(31)
    #expect(await notifier.sendTest(toDevice: "someone-else")?.code == .notSupported)
    transport.respond(APNsResponse(status: 410, reason: "Unregistered"))
    #expect(await notifier.sendTest(toDevice: device)?.code == .adapterFailed)
    clock.advance(31)
    // The rejected token was dropped, so the device has nothing to push to any more.
    #expect(await notifier.sendTest(toDevice: device)?.code == .notSupported)
    #expect(transport.requests.count == 2)
  }

  @Test func doneConfigIsOffByDefaultAndTurnsOnByEnvironmentOrFile() throws {
    let directory = try makeTempDirectory()
    #expect(HostConfig(dataDirectory: directory).pushDone == false)
    #expect(try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path]).pushDone == false)
    #expect(try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path, "TAMOK_PUSH_DONE": "1"]).pushDone)
    let file = directory.appendingPathComponent("config.json")
    try Data(#"{"pushEnabled": true, "pushDone": true}"#.utf8).write(to: file)
    #expect(try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path]).pushDone)
  }
}

/// The same over a real WebSocket: `viewing` reaches the presence table, `requestTestPush` gets one
/// `writeResult` and one audit entry.
@Suite(.timeLimit(.minutes(5)))
struct PushOverWebSocketTests {
  @Test func viewingAndTestPushOverTheWire() async throws {
    let transport = FakePushTransport()
    let host = try await TestHost.start(pushClient: PushFixtures.client(transport, clock: TestClock()))
    let paired = try await host.pairDevice()
    let client = host.connect(token: paired.token)
    try await client.hello(deviceId: paired.deviceId)
    _ = try await client.receive { frame -> Bool? in
      if case .snapshot = frame {
        return true
      }
      return nil
    }

    try await client.send(.viewing(sessionId: "fixture:demo-1"))
    try await eventually { await host.runtime.server.presence.isViewed("fixture:demo-1") }

    // No token yet: the host says so instead of pretending.
    try await client.send(.requestTestPush(requestId: "t1"))
    let first = try await client.receive { $0.writeResult("t1") }
    #expect(first?.code == .notSupported)

    try await client.send(.registerPushToken(token: PushFixtures.token, environment: .sandbox))
    try await client.send(.requestTestPush(requestId: "t2"))
    #expect(try await client.receive { $0.writeResult("t2") } == .some(nil))
    try await client.send(.requestTestPush(requestId: "t3"))
    #expect(try await client.receive { $0.writeResult("t3") }?.code == .rateLimited)

    let tests = transport.requests.filter { String(bytes: $0.body, encoding: .utf8)?.contains("Tamok test") == true }
    #expect(tests.count == 1)
    let audit = await host.runtime.audit.entries().filter { $0.kind == .testPush }
    #expect(audit.map(\.result) == ["notSupported", "ok", "rateLimited"])
    #expect(audit.allSatisfy { $0.deviceId == paired.deviceId && $0.sessionId.isEmpty })

    try await client.send(.viewing(sessionId: nil))
    try await eventually { await !host.runtime.server.presence.isViewed("fixture:demo-1") }
    try await client.send(.viewing(sessionId: nil, focusedTerminal: "fixture:demo-1"))
    try await eventually { await host.runtime.server.presence.isViewed("fixture:demo-1") }
    client.close()
    try await eventually { await !host.runtime.server.presence.isViewed("fixture:demo-1") }
    await host.stop()
  }

  @Test func aTestPushWithPushOffIsRefused() async throws {
    let host = try await TestHost.start()
    let paired = try await host.pairDevice()
    let client = host.connect(token: paired.token)
    try await client.hello(deviceId: paired.deviceId)
    try await client.send(.requestTestPush(requestId: "t1"))
    let result = try await client.receive { $0.writeResult("t1") }
    #expect(result?.code == .notSupported)
    #expect(result?.message.contains("Push is off") == true)
    client.close()
    await host.stop()
  }
}
