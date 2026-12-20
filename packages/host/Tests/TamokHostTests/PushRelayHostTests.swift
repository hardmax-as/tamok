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
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// The host's side of the push relay (TAM-147, docs/PUSH-RELAY.md), against a fake relay. Nothing here talks to the
// network or reads the real Keychain.

/// A recorded request to the fake relay.
struct RelayCall: Equatable {
  var method: String
  var path: String
  var headers: [String: String]
  var body: Data
}

/// Records requests, checks each signature against the registration's send key, and answers from a script
/// (default `200 {"ok": true}`).
final class FakeRelay: RelayTransport {
  struct Answer {
    var status: Int
    var body: String
  }

  private struct State {
    var calls: [RelayCall] = []
    var script: [Answer] = []
    var failNetwork = false
  }

  private let state = Mutex(State())

  var calls: [RelayCall] {
    state.withLock { $0.calls }
  }

  func answer(_ status: Int, _ body: String = #"{"ok":true}"#) {
    state.withLock { $0.script.append(Answer(status: status, body: body)) }
  }

  func failNetwork() {
    state.withLock { $0.failNetwork = true }
  }

  func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
    let normalizedHeaders = Dictionary(
      uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) }
    )
    let call = RelayCall(
      method: request.httpMethod ?? "",
      path: request.url?.path ?? "",
      headers: normalizedHeaders,
      body: request.httpBody ?? Data()
    )
    let next: Answer? = try state.withLock {
      if $0.failNetwork {
        throw URLError(.notConnectedToInternet)
      }
      $0.calls.append(call)
      return $0.script.isEmpty ? nil : $0.script.removeFirst()
    }
    let answer = next ?? Answer(status: 200, body: #"{"ok":true}"#)
    return (answer.status, Data(answer.body.utf8))
  }

  /// Whether `call` carries a valid signature by `key` for `scope`, with this host's install id.
  static func isSigned(_ call: RelayCall, key: String, hostID: String) -> Bool {
    guard let time = call.headers[PushRelaySignature.timeHeader].flatMap(Int.init) else { return false }
    let request = PushRelaySignature.Request(
      method: call.method, path: call.path, body: call.body, host: hostID, time: time
    )
    return PushRelaySignature.headers(for: request, key: key, scope: .send) == call.headers.filter {
      $0.key.hasPrefix("tamok-relay-")
    }
  }
}

enum RelayFixtures {
  static let origin = PushRelayOrigin.production
  static let hostID = "aG9zdC1pbnN0YWxsLWlk"
  static let sendKey = "qF5YL4lGHWN1RbpKf2NJ83_j5JgdGphjhdGAHEdJrBs"

  static func registration(
    handle: String = "dGFtb2stdGVzdC1oYW5kbA",
    environment: PushEnvironment = .production,
    relay: String = origin
  ) -> PushRelayRegistration {
    PushRelayRegistration(relay: relay, handle: handle, sendKey: sendKey, environment: environment)
  }

  static let otherHandle = "b3RoZXItaGFuZGxlLTEyMw"

  static func sender(_ relay: FakeRelay, clock: TestClock = TestClock()) -> PushRelaySender {
    PushRelaySender(origin: origin, hostID: hostID, transport: relay, now: { clock.now })
  }

  static func json(_ data: Data) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushRelaySenderTests {
  @Test func aPushIsSignedWithTheSendKeyAndCarriesNoFreeText() async throws {
    let relay = FakeRelay()
    let message = try #require(PushPayload.alertMessage(
      kind: .needsYou, agent: "claude-code", hostName: "Jakob's MacBook Pro", sessionID: "zmx:secret-repo",
      preview: PushPreviewContent(title: "Claude needs you · secret-repo", body: "Bash: rm -rf build")
    ))
    let key = PushPreviewKey.generate()
    let body = try #require(message.relayBody(for: key))
    let delivery = await RelayFixtures.sender(relay).push(body, with: RelayFixtures.registration())
    #expect(delivery == .delivered)

    let call = try #require(relay.calls.first)
    #expect(call.method == "POST")
    #expect(call.path == "/v1/registrations/dGFtb2stdGVzdC1oYW5kbA/push")
    #expect(FakeRelay.isSigned(call, key: RelayFixtures.sendKey, hostID: RelayFixtures.hostID))
    #expect(call.headers[PushRelaySignature.hostHeader] == RelayFixtures.hostID)
    let text = try #require(String(data: call.body, encoding: .utf8))
    for secret in ["Jakob", "MacBook", "secret-repo", "rm -rf", "zmx:", RelayFixtures.sendKey] {
      #expect(!text.contains(secret), "\(secret) must not reach the relay")
    }
    let json = try RelayFixtures.json(call.body)
    #expect(json["v"] as? Int == 1)
    #expect(json["kind"] as? String == "needs-you")
    #expect(json["agent"] as? String == "claude")
    #expect(json["session"] as? String == PushReference.forSession("zmx:secret-repo"))
    // Only the phone's key opens the preview.
    let previewJSON = try JSONSerialization.data(withJSONObject: #require(json["preview"]))
    let envelope = try JSONDecoder().decode(PushPreviewEnvelope.self, from: previewJSON)
    #expect(PushPreviewCrypto.open(envelope, with: key)?.body == "Bash: rm -rf build")
    #expect(PushPreviewCrypto.open(envelope, with: .generate()) == nil)
  }

  @Test func relayAnswersMapToWhatTheHostDoesNext() async {
    let relay = FakeRelay()
    let sender = RelayFixtures.sender(relay)
    let body = Data(#"{"v":1,"kind":"test","agent":"agent"}"#.utf8)
    let registration = RelayFixtures.registration()
    let cases: [(FakeRelay.Answer, APNsDelivery)] = [
      (.init(status: 200, body: #"{"ok":true}"#), .delivered),
      (.init(status: 404, body: #"{"error":"unknown-registration"}"#), .tokenRejected(status: 404)),
      (.init(status: 410, body: #"{"error":"gone"}"#), .tokenRejected(status: 410)),
      (.init(status: 401, body: #"{"error":"unauthorized"}"#), .tokenRejected(status: 401)),
      (.init(status: 401, body: #"{"error":"clock-skew"}"#), .failed(status: 401, reason: "clock-skew")),
      (.init(status: 429, body: #"{"error":"rate-limited"}"#), .failed(status: 429, reason: "rate-limited")),
      (.init(status: 502, body: #"{"error":"apns-unavailable"}"#), .failed(status: 502, reason: "apns-unavailable")),
      (.init(status: 503, body: "<html>busy</html>"), .failed(status: 503, reason: nil)),
    ]
    for (answer, expected) in cases {
      relay.answer(answer.status, answer.body)
      #expect(await sender.push(body, with: registration) == expected, "\(answer.status) \(answer.body)")
    }
    relay.failNetwork()
    #expect(await sender.push(body, with: registration) == .failed(status: nil, reason: nil))
  }

  @Test func aRegistrationOnAnotherRelayIsNeverContacted() async {
    let relay = FakeRelay()
    let elsewhere = RelayFixtures.registration(relay: PushRelayOrigin.preview)
    #expect(await RelayFixtures.sender(relay).push(Data("{}".utf8), with: elsewhere)
      == .failed(status: nil, reason: "other-relay"))
    #expect(await RelayFixtures.sender(relay).unregister(elsewhere) == false)
    #expect(relay.calls.isEmpty)
  }

  @Test func unregisterIsASignedDeleteWithoutABody() async throws {
    let relay = FakeRelay()
    #expect(await RelayFixtures.sender(relay).unregister(RelayFixtures.registration()))
    let call = try #require(relay.calls.first)
    #expect(call.method == "DELETE")
    #expect(call.path == "/v1/registrations/dGFtb2stdGVzdC1oYW5kbA")
    #expect(call.body.isEmpty)
    #expect(FakeRelay.isSigned(call, key: RelayFixtures.sendKey, hostID: RelayFixtures.hostID))
  }

  @Test func theHostInstallIdIsMadeOnceAndKeptPrivate() throws {
    let directory = try makeTempDirectory()
    let first = try PushRelayHostID.load(directory: directory)
    #expect(PushRelaySignature.isHostID(first))
    #expect(try PushRelayHostID.load(directory: directory) == first)
    let attributes = try FileManager.default.attributesOfItem(
      atPath: directory.appending(path: PushRelayHostID.fileName).path
    )
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushRelayMessageTests {
  static func kind(_ message: PushMessage?) throws -> [String] {
    let body = try #require(message?.relayBody(for: nil))
    let json = try RelayFixtures.json(body)
    #expect(json["preview"] == nil)
    return [json["kind"] as? String, json["agent"] as? String].compactMap(\.self)
  }

  @Test func everyAlertTheHostSendsHasARelayKind() throws {
    let done = PushPayload.alertMessage(kind: .done, agent: "codex", hostName: "h", sessionID: "s")
    #expect(try Self.kind(done) == ["done", "codex"])
    let failed = PushPayload.alertMessage(kind: .failed, agent: "x", hostName: "h", sessionID: "s")
    #expect(try Self.kind(failed) == ["failed", "agent"])
    #expect(try Self.kind(PushPayload.testMessage(hostName: "h", preview: false)) == ["test", "agent"])
    let window = UsageWindow(id: "w", agent: "opencode", windowMinutes: 300, percentUsed: 81, resetsAt: nil)
    let limit = PushPayload.limitMessage(
      UsageLimitAlerts.Alert(kind: .reached(80), window: window), hostName: "h", now: Date(), preview: true
    )
    // The sealed preview needs a device key; without one the relay body carries none.
    #expect(try Self.kind(limit) == ["limit", "opencode"])
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushRelayDeviceStoreTests {
  @Test func aDeviceHasOneRouteAtATime() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let (code, _) = try await store.createPairingCode()
    let device = try await store.pair(code: code, deviceName: "iPhone")
    try await store.setPushToken(PushFixtures.token, environment: .production, deviceId: device.deviceId)
    #expect(try await store.setPushRelay(RelayFixtures.registration(), deviceId: device.deviceId) == nil)
    let afterRelay = await store.list().first
    #expect(afterRelay?.pushToken == nil && afterRelay?.pushEnvironment == nil)
    #expect(await store.pushTargets().isEmpty)
    #expect(await store.relayTargets(origin: RelayFixtures.origin).map(\.deviceId) == [device.deviceId])
    #expect(await store.relayTargets(origin: PushRelayOrigin.preview).isEmpty)

    // A new handle replaces the old one, which the caller deletes at the relay.
    let replaced = try await store.setPushRelay(
      RelayFixtures.registration(handle: RelayFixtures.otherHandle), deviceId: device.deviceId
    )
    #expect(replaced == RelayFixtures.registration())

    try await store.setPushToken(PushFixtures.token, environment: .sandbox, deviceId: device.deviceId)
    #expect(await store.list().first?.pushRelay == nil)
    #expect(await store.relayTargets(origin: RelayFixtures.origin).isEmpty)
  }

  @Test func aRegistrationTheRelayRejectsIsForgotten() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let (code, _) = try await store.createPairingCode()
    let device = try await store.pair(code: code, deviceName: "iPhone")
    try await store.setPushRelay(RelayFixtures.registration(), deviceId: device.deviceId)
    #expect(try await store.removePushRelay(handle: RelayFixtures.registration().handle))
    #expect(await store.list().first?.pushRelay == nil)
    #expect(try await store.removePushRelay(handle: RelayFixtures.registration().handle) == false)
  }

  @Test func anInvalidRegistrationIsRefused() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let (code, _) = try await store.createPairingCode()
    let device = try await store.pair(code: code, deviceName: "iPhone")
    var broken = RelayFixtures.registration()
    broken.sendKey = "short"
    await #expect(throws: DeviceStoreError.self) { try await store.setPushRelay(broken, deviceId: device.deviceId) }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushRelayRoutingTests {
  /// Two phones: one with a direct token, one through the relay. Each gets its push by its own route.
  @Test func eachDeviceIsReachedByItsOwnRoute() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let direct = try await pairedDevice(store)
    let relayed = try await pairedDevice(store)
    try await store.setPushToken(PushFixtures.token, environment: .production, deviceId: direct)
    try await store.setPushRelay(RelayFixtures.registration(), deviceId: relayed)
    let apns = FakePushTransport()
    let relay = FakeRelay()
    let sender = PushSender(
      devices: store, client: PushFixtures.client(apns, clock: TestClock()), relay: RelayFixtures.sender(relay)
    )
    let message = try #require(
      PushPayload.alertMessage(kind: .needsYou, agent: "claude", hostName: "h", sessionID: "s")
    )
    let results = await sender.broadcast(message, collapseID: "s")
    #expect(Set(results.map(\.deviceId)) == [direct, relayed])
    #expect(results.first { $0.deviceId == relayed }?.viaRelay == true)
    #expect(results.first { $0.deviceId == relayed }?.summary == "relay production 200")
    #expect(apns.requests.count == 1)
    #expect(relay.calls.count == 1)
  }

  @Test func aGoneRegistrationIsDroppedSoTheNextPushSkipsIt() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let device = try await pairedDevice(store)
    try await store.setPushRelay(RelayFixtures.registration(), deviceId: device)
    let relay = FakeRelay()
    relay.answer(410, #"{"error":"gone"}"#)
    let sender = PushSender(devices: store, client: nil, relay: RelayFixtures.sender(relay))
    let message = try #require(PushPayload.testMessage(hostName: "h", preview: false))
    #expect(await sender.broadcast(message, collapseID: nil).first?.delivery == .tokenRejected(status: 410))
    #expect(await store.list().first?.pushRelay == nil)
    #expect(await sender.broadcast(message, collapseID: nil).isEmpty)
    #expect(relay.calls.count == 1)
  }

  @Test func withoutARelaySenderRelayDevicesAreLeftAlone() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let device = try await pairedDevice(store)
    try await store.setPushRelay(RelayFixtures.registration(), deviceId: device)
    let apns = FakePushTransport()
    let sender = PushSender(devices: store, client: PushFixtures.client(apns, clock: TestClock()))
    let message = try #require(PushPayload.testMessage(hostName: "h", preview: false))
    #expect(await sender.broadcast(message, collapseID: nil).isEmpty)
    #expect(await sender.send(message, toDevice: device) == nil)
    #expect(apns.requests.isEmpty)
  }

  @Test func aTestPushThroughTheRelaySaysWhatWentWrong() {
    func error(_ delivery: APNsDelivery) -> String? {
      PushNotifier.testError(PushResult(deviceId: "d", environment: .production, delivery: delivery, viaRelay: true))?
        .message
    }
    #expect(error(.delivered) == nil)
    #expect(error(.tokenRejected(status: 410))?.contains("relay no longer knows this phone") == true)
    #expect(error(.failed(status: 401, reason: "clock-skew"))?.contains("clock") == true)
    #expect(error(.failed(status: 502, reason: "apns-unavailable")) == "The push relay answered 502 apns-unavailable")
  }

  private func pairedDevice(_ store: DeviceStore) async throws -> String {
    let (code, _) = try await store.createPairingCode()
    return try await store.pair(code: code, deviceName: "iPhone").deviceId
  }
}
