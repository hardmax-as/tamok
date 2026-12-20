#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PushTokenStoreTests {
  @Test func tokensArePersistedPerDeviceAndValidated() async throws {
    let keys = FixturePreviewKeys()
    let directory = try makeTempDirectory()
    let store = DeviceStore(directory: directory, previewKeys: keys)
    let (code, _) = try await store.createPairingCode()
    let device = try await store.pair(code: code, deviceName: "Phone")
    try await store.setPushToken(PushFixtures.token.uppercased(), environment: .production, deviceId: device.deviceId)

    let reopened = DeviceStore(directory: directory, previewKeys: keys)
    let expectedTarget = await reopened.pushTargets() == [
      PushTarget(
        deviceId: device.deviceId,
        token: PushFixtures.token,
        environment: .production,
        previewKey: device.pushKey
      ),
    ]
    #expect(expectedTarget)

    for bad in ["xyz", String(repeating: "a", count: 202), "abc", "", "ab cd ef 01 23 45 67 89"] {
      await #expect(throws: DeviceStoreError.invalidPushToken) {
        try await store.setPushToken(bad, environment: .sandbox, deviceId: device.deviceId)
      }
    }
    try await store.setPushToken(String(repeating: "a", count: 200), environment: .sandbox, deviceId: device.deviceId)
    #expect(await store.pushTargets().first?.token.count == 200)
  }

  @Test func revokeRemovesTheTokenAndATokenMovesToTheNewestDevice() async throws {
    let (store, first) = try await PushFixtures.store()
    let (code, _) = try await store.createPairingCode()
    let second = try await store.pair(code: code, deviceName: "Phone again")
    try await store.setPushToken(PushFixtures.token, environment: .sandbox, deviceId: second.deviceId)
    #expect(await store.pushTargets().map(\.deviceId) == [second.deviceId])
    #expect(await store.contains(id: first))

    try await store.revoke(id: second.deviceId)
    #expect(await store.pushTargets().isEmpty)
  }

  @Test func connectionRepliesWithAnErrorForAnInvalidToken() async throws {
    let (store, device) = try await PushFixtures.store()
    let error = await ClientConnection.registerPushToken("nothex!", .sandbox, deviceId: device, devices: store)
    #expect(error?.code == .notSupported)
    #expect(await ClientConnection.registerPushToken(
      PushFixtures.otherToken,
      .production,
      deviceId: device,
      devices: store
    ) == nil)
    #expect(await store.pushTargets().first?.environment == .production)
  }

  @Test func rejectedTokensAreDroppedButTheDeviceStaysPaired() async throws {
    let (store, device) = try await PushFixtures.store()
    let transport = FakePushTransport()
    let sender = PushSender(devices: store, client: PushFixtures.client(transport, clock: TestClock()))

    transport.respond(APNsResponse(status: 403, reason: "InvalidProviderToken"))
    _ = await sender.broadcast(payload: Data("{}".utf8), collapseID: nil)
    #expect(await store.pushTargets().count == 1)

    transport.respond(APNsResponse(status: 410, reason: "Unregistered"))
    let results = await sender.broadcast(payload: Data("{}".utf8), collapseID: nil)
    #expect(results.map(\.delivery) == [.tokenRejected(status: 410)])
    #expect(await store.pushTargets().isEmpty)
    #expect(await store.contains(id: device))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushNotifierTests {
  func makeNotifier(clock: TestClock) async throws -> (PushNotifier, FakePushTransport) {
    let (store, _) = try await PushFixtures.store()
    let transport = FakePushTransport()
    let notifier = PushNotifier(
      hostName: "example-mac",
      sender: PushSender(devices: store, client: PushFixtures.client(transport, clock: clock)),
      now: { clock.now },
      log: { _ in }
    )
    return (notifier, transport)
  }

  func titles(_ transport: FakePushTransport) -> [String] {
    transport.requests.compactMap { request in
      let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]
      return ((json?["aps"] as? [String: Any])?["alert"] as? [String: String])?["title"]
    }
  }

  @Test func pushesOnlyOnTransitionsIntoNeedsYouOrFailed() async throws {
    let clock = TestClock()
    let (notifier, transport) = try await makeNotifier(clock: clock)
    let (frames, registry) = AsyncStream.makeStream(of: ServerFrame.self)
    let session = { (id: String, state: SessionState) in PushFixtures.session(id, state) }
    var seq: UInt64 = 0
    func update(_ summary: SessionSummary) {
      seq += 1
      registry.yield(.sessionUpdated(seq: seq, session: summary))
    }
    registry.yield(.snapshot(seq: 0, sessions: [session("a", .needsYou(reason: .permission))]))
    update(session("a", .needsYou(reason: .permission))) // already waiting at startup: baseline
    update(session("b", .working))
    update(session("b", .needsYou(reason: .permission))) // push 1
    update(session("b", .needsYou(reason: .question))) // still needs you
    update(session("c", .done)) // done never pushes
    update(PushFixtures.session("c", .failed, agent: "codex")) // push 2
    update(PushFixtures.session("d", .needsYou(reason: .input), agent: "shell")) // a new session that needs you: push 3
    registry.yield(.sessionRemoved(seq: seq + 1, id: "d"))
    registry.finish()
    await notifier.run(frames)

    #expect(titles(transport) == ["Claude needs you", "Codex failed", "Agent needs you"])
    let alerts = transport.requests.filter { $0.headers["apns-push-type"] == "alert" }
    #expect(alerts.map { $0.headers["apns-collapse-id"] } == ["b", "c", "d"].map(PushReference.forSession))
    // d was removed while it needed the user: its alert is cleared silently.
    #expect(transport.requests.count { $0.headers["apns-push-type"] == "background" } == 1)
    for request in transport.requests {
      let body = String(bytes: request.body, encoding: .utf8) ?? ""
      #expect(!body.contains("secret") && !body.contains("rm -rf") && !body.contains("/Users"))
    }
  }

  @Test func atMostOnePushPerSessionPerTenMinutes() async throws {
    let clock = TestClock()
    let (notifier, transport) = try await makeNotifier(clock: clock)
    let session = { (id: String, state: SessionState) in PushFixtures.session(id, state) }
    await notifier.handle(.snapshot(seq: 0, sessions: []))
    #expect(await notifier.handle(.sessionUpdated(seq: 1, session: session("a", .needsYou(reason: .permission))))
      == .needsYou)
    await notifier.handle(.sessionUpdated(seq: 2, session: session("a", .working)))
    // A flapping status cannot buzz the phone again within 10 minutes. Its first alert was
    // cleared when it went back to work, so the new one returns to the list without a sound.
    clock.advance(300)
    #expect(await notifier.handle(.sessionUpdated(seq: 3, session: session("a", .failed))) == .failed)
    #expect(await notifier.handle(.sessionUpdated(seq: 4, session: session("a", .needsYou(reason: .input)))) == nil)
    #expect(await notifier.handle(.sessionUpdated(seq: 5, session: session("b", .failed))) == .failed)
    await notifier.handle(.sessionUpdated(seq: 6, session: session("a", .working)))
    clock.advance(301)
    #expect(await notifier.handle(.sessionUpdated(seq: 7, session: session("a", .needsYou(reason: .question))))
      == .needsYou)
    let alerts = transport.requests.filter { $0.headers["apns-push-type"] == "alert" }
    let sounds = alerts.map { request in
      let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]
      return (json?["aps"] as? [String: Any])?["sound"] as? String
    }
    #expect(sounds == ["default", nil, "default", "default"])
  }

  @Test func subscribesToTheRegistryAfterItsFirstDiscovery() async throws {
    let clock = TestClock()
    let (notifier, transport) = try await makeNotifier(clock: clock)
    let registry = SessionRegistry(refreshInterval: .seconds(3600))
    await registry.record(HookSignal(agentSessionID: "s1", state: .needsYou(reason: .permission), at: clock.now))
    await notifier.start(registry: registry)
    await registry.record(HookSignal(agentSessionID: "s2", state: .working, at: clock.now))
    await registry.record(HookSignal(agentSessionID: "s2", state: .needsYou(reason: .permission), at: clock.now))
    try await eventually { transport.requests.count == 1 }
    #expect(transport.requests.first?.headers["apns-collapse-id"] == PushReference.forSession("hook:s2"))
    await notifier.stop()
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushConfigTests {
  @Test func pushIsOffByDefault() throws {
    let directory = try makeTempDirectory()
    #expect(HostConfig(dataDirectory: directory).pushEnabled == false)
    let loaded = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    #expect(loaded.pushEnabled == false)
    #expect(loaded.apns == APNsSettings())
    #expect(loaded.apns.sandboxKey == APNsKeyReference(keychainService: "tamok-apns-sandbox", keyID: "SHQKPH7K7M"))
    #expect(loaded.apns.productionKey.keychainService == "tamok-apns-production")
    #expect(loaded.apns.topic == "com.hardmax.tamok")

    let runtime = try HostRuntime(
      config: HostConfig(dataDirectory: directory),
      pushClient: PushFixtures.client(FakePushTransport(), clock: TestClock())
    )
    #expect(runtime.push == nil)
  }

  @Test func pushTurnsOnByFlagEnvironmentOrConfigFile() throws {
    let directory = try makeTempDirectory()
    #expect(try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path, "TAMOK_PUSH": "1"]).pushEnabled)
    try Data(#"{"pushEnabled": true, "apnsTopic": "com.example.app"}"#.utf8)
      .write(to: directory.appendingPathComponent("config.json"))
    let fromFile = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    #expect(fromFile.pushEnabled)
    #expect(fromFile.apns.topic == "com.example.app")

    #expect(try TamokCommandLine.parse(["serve", "--push"]) == .serve(port: nil, fixtures: false, push: true))
    #expect(try TamokCommandLine.parse(["push-test"]) == .pushTest(nil))
    #expect(try TamokCommandLine.parse(["push-test", "--production"]) == .pushTest(.production))
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["push-test", "--bogus"]) }

    let runtime = try HostRuntime(
      config: HostConfig(dataDirectory: directory, pushEnabled: true),
      pushClient: PushFixtures.client(FakePushTransport(), clock: TestClock())
    )
    #expect(runtime.push != nil)
  }
}

/// Resolved sessions remove their stale alert from the phone with a silent background push.
@Suite(.timeLimit(.minutes(5)))
struct PushClearTests {
  static let sessionID = "zmx:secret-repo-login"

  func makeNotifier(clock: TestClock) async throws -> (PushNotifier, FakePushTransport) {
    try await PushNotifierTests().makeNotifier(clock: clock)
  }

  func json(_ request: APNsRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
  }

  func isClear(_ request: APNsRequest) -> Bool {
    request.headers["apns-push-type"] == "background"
  }

  @Test func resolvedSessionSendsASilentClearPushWithoutPlaintext() async throws {
    let clock = TestClock()
    let (notifier, transport) = try await makeNotifier(clock: clock)
    let id = Self.sessionID
    await notifier.handle(.snapshot(seq: 0, sessions: [PushFixtures.session(id, .working)]))
    #expect(await notifier.handle(.sessionUpdated(
      seq: 1,
      session: PushFixtures.session(id, .needsYou(reason: .permission))
    ))
      == .needsYou)
    await notifier.handle(.sessionUpdated(seq: 2, session: PushFixtures.session(id, .working)))

    let requests = transport.requests
    #expect(requests.count == 2)
    let clear = try #require(requests.last)
    #expect(isClear(clear))
    #expect(clear.headers["apns-priority"] == "5")
    #expect(clear.headers["apns-collapse-id"] == nil)
    let aps = try #require(json(clear)["aps"] as? [String: Any])
    #expect(aps.keys.sorted() == ["content-available"])
    #expect(aps["content-available"] as? Int == 1)
    let tamok = try #require(json(clear)["tamok"] as? [String: Any])
    #expect(tamok["clearSession"] as? String == PushReference.forSession(id))
    #expect(tamok["session"] == nil && tamok["preview"] == nil)
    let body = String(bytes: clear.body, encoding: .utf8) ?? ""
    for secret in [id, "secret", "login", "fix the", "/Users", "feat/", "rm -rf"] {
      #expect(!body.contains(secret))
    }
    // Only once: the session stays resolved.
    await notifier.handle(.sessionUpdated(seq: 3, session: PushFixtures.session(id, .idle)))
    #expect(transport.requests.count(where: isClear) == 1)
  }

  @Test func removedAndSnapshotResolvedSessionsAreCleared() async throws {
    let clock = TestClock()
    let (notifier, transport) = try await makeNotifier(clock: clock)
    await notifier.handle(.snapshot(seq: 0, sessions: []))
    await notifier.handle(.sessionUpdated(seq: 1, session: PushFixtures.session("a", .failed)))
    await notifier.handle(.sessionUpdated(seq: 2, session: PushFixtures.session("b", .needsYou(reason: .question))))
    await notifier.handle(.sessionUpdated(seq: 3, session: PushFixtures.session("c", .needsYou(reason: .question))))
    await notifier.handle(.sessionRemoved(seq: 4, id: "a"))
    // A resnapshot after a reconnect: b is idle now, c still needs the user.
    await notifier.handle(.snapshot(seq: 5, sessions: [
      PushFixtures.session("b", .idle), PushFixtures.session("c", .needsYou(reason: .question)),
    ]))
    let cleared = transport.requests.filter(isClear)
      .compactMap { (json($0)["tamok"] as? [String: Any])?["clearSession"] as? String }
    #expect(cleared == ["a", "b"].map(PushReference.forSession))
  }

  @Test func neverAlertedOrDoneSessionsAreNotCleared() async throws {
    let clock = TestClock()
    let (store, _) = try await PushFixtures.store()
    let transport = FakePushTransport()
    let notifier = PushNotifier(
      hostName: "example-mac",
      sender: PushSender(devices: store, client: PushFixtures.client(transport, clock: clock)),
      pushDone: true,
      now: { clock.now },
      log: { _ in }
    )
    await notifier.handle(.snapshot(seq: 0, sessions: [PushFixtures.session("a", .needsYou(reason: .permission))]))
    // Waiting at startup was never alerted, so resolving it sends nothing.
    await notifier.handle(.sessionUpdated(seq: 1, session: PushFixtures.session("a", .working)))
    clock.advance(30)
    #expect(await notifier.handle(.sessionUpdated(seq: 2, session: PushFixtures.session("a", .idle))) == .done)
    await notifier.handle(.sessionUpdated(seq: 3, session: PushFixtures.session("a", .working)))
    #expect(transport.requests.count(where: isClear) == 0)
    // An alert APNs rejected was never delivered, so there is nothing to clear either.
    transport.respond(APNsResponse(status: 500, reason: "InternalServerError"))
    await notifier.handle(.sessionUpdated(seq: 4, session: PushFixtures.session("b", .failed)))
    transport.respond(APNsResponse(status: 200))
    await notifier.handle(.sessionUpdated(seq: 5, session: PushFixtures.session("b", .idle)))
    #expect(transport.requests.count(where: isClear) == 0)
  }

  @Test func alertReturnsQuietlyWhenTheSessionNeedsYouAgainInsideTheCooldown() async throws {
    let clock = TestClock()
    let (notifier, transport) = try await makeNotifier(clock: clock)
    await notifier.handle(.snapshot(seq: 0, sessions: []))
    await notifier.handle(.sessionUpdated(seq: 1, session: PushFixtures.session("a", .needsYou(reason: .permission))))
    await notifier.handle(.sessionUpdated(seq: 2, session: PushFixtures.session("a", .working)))
    clock.advance(60)
    #expect(await notifier.handle(.sessionUpdated(
      seq: 3,
      session: PushFixtures.session("a", .needsYou(reason: .question))
    ))
      == .needsYou)
    let quiet = try #require(transport.requests.last)
    #expect(quiet.headers["apns-push-type"] == "alert")
    let aps = try #require(json(quiet)["aps"] as? [String: Any])
    #expect(aps["sound"] == nil)
    #expect(aps["interruption-level"] as? String == "passive")
    // Without a clear in between, the cooldown still holds.
    #expect(await notifier.handle(.sessionUpdated(seq: 4, session: PushFixtures.session("a", .failed))) == nil)
    #expect(transport.requests.count == 3)
  }

  @Test func clearMessageCarriesOnlyTheOpaqueReference() throws {
    let message = try #require(PushPayload.clearMessage(sessionID: "zmx:client-acme", hostName: "studio"))
    #expect(message.relayBody(for: nil) == nil)
    let data = try #require(message.payload(for: nil))
    let text = String(bytes: data, encoding: .utf8) ?? ""
    #expect(text.contains(PushReference.forSession("zmx:client-acme")))
    #expect(!text.contains("acme") && !text.contains("alert") && !text.contains("sound"))
    #expect(PushPayload.clearMessage(sessionID: String(repeating: "x", count: 600), hostName: "studio") == nil)
    let request = APNsClient(topic: "t", transport: FakePushTransport(), signers: [:])
      .makeRequest(
        payload: data,
        deviceToken: PushFixtures.token,
        environment: .sandbox,
        collapseID: nil,
        jwt: "jwt",
        priority: "10",
        pushType: "background"
      )
    #expect(request.headers["apns-push-type"] == "background")
    #expect(request.headers["apns-priority"] == "5")
  }
}
