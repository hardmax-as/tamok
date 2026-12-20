import Foundation
@testable import TamokProtocol
import Testing

/// One signed request of `push-relay-signature-vector.v1.json`.
struct RelayVectorRequest: Decodable {
  var name: String
  var key: String
  var method: String
  var path: String
  var time: String
  var host: String
  var body: String
  var bodySha256: String
  var signature: String
}

/// The push relay's wire types and request signature (TAM-147, docs/PUSH-RELAY.md).
@Suite(.timeLimit(.minutes(5)))
struct PushRelayTests {
  struct Vector: Decodable {
    var handle: String
    var ownerKey: String
    var sendKey: String
    var requests: [RelayVectorRequest]
  }

  static func vector() throws -> Vector {
    let url = GoldenFixtureTests.fixtures.appending(path: "push-relay-signature-vector.v1.json")
    return try JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
  }

  static let registration = PushRelayRegistration(
    relay: PushRelayOrigin.production,
    handle: "dGFtb2stdGVzdC1oYW5kbA",
    sendKey: "qF5YL4lGHWN1RbpKf2NJ83_j5JgdGphjhdGAHEdJrBs",
    environment: .production
  )

  /// The same vector the relay's own tests check, computed independently with openssl.
  @Test func signaturesMatchTheSharedVector() throws {
    let vector = try Self.vector()
    #expect(vector.requests.count == 3)
    for request in vector.requests {
      let scope = try #require(PushRelaySignature.Scope(rawValue: request.key))
      let key = scope == .owner ? vector.ownerKey : vector.sendKey
      let signed = try PushRelaySignature.Request(
        method: request.method,
        path: request.path,
        body: Data(request.body.utf8),
        host: request.host,
        time: #require(Int(request.time))
      )
      #expect(signed.canonical.hasSuffix("\n" + request.bodySha256), "\(request.name)")
      let headers = try #require(PushRelaySignature.headers(for: signed, key: key, scope: scope))
      #expect(headers[PushRelaySignature.signatureHeader] == request.signature, "\(request.name)")
      #expect(headers[PushRelaySignature.keyHeader] == request.key)
      #expect(headers[PushRelaySignature.timeHeader] == request.time)
      #expect(headers[PushRelaySignature.hostHeader] == (request.host.isEmpty ? nil : request.host))
    }
  }

  @Test func aKeyThatIsNot32BytesSignsNothing() {
    let request = PushRelaySignature.Request(method: "DELETE", path: "/v1/registrations/x", time: 1)
    #expect(PushRelaySignature.headers(for: request, key: "short", scope: .send) == nil)
    #expect(PushRelaySignature.headers(for: request, key: String(repeating: "A", count: 42), scope: .send) == nil)
    #expect(PushRelaySignature.headers(for: request, key: String(repeating: "!", count: 43), scope: .send) == nil)
  }

  @Test func onlyHTTPSOriginsCount() {
    #expect(PushRelayOrigin.normalized("https://tamok-push.hardmax.no") == PushRelayOrigin.production)
    #expect(PushRelayOrigin.normalized("https://TAMOK-PUSH.hardmax.no/") == PushRelayOrigin.production)
    #expect(PushRelayOrigin.normalized("https://relay.example:8443") == "https://relay.example:8443")
    #expect(PushRelayOrigin.normalized("http://tamok-push.hardmax.no") == nil)
    #expect(PushRelayOrigin.normalized("https://tamok-push.hardmax.no/v1") == nil)
    #expect(PushRelayOrigin.normalized("https://user:pass@tamok-push.hardmax.no") == nil)
    #expect(PushRelayOrigin.normalized("https://tamok-push.hardmax.no?x=1") == nil)
    #expect(PushRelayOrigin.normalized("tamok-push.hardmax.no") == nil)
    #expect(PushRelayOrigin.known == [PushRelayOrigin.production, PushRelayOrigin.preview])
  }

  @Test func aRegistrationIsValidOnlyWithAHandleAKeyAndAnOrigin() {
    #expect(Self.registration.isValid)
    var broken = Self.registration
    broken.handle = "not-a-handle"
    #expect(!broken.isValid)
    broken = Self.registration
    broken.sendKey = "short"
    #expect(!broken.isValid)
    broken = Self.registration
    broken.relay = "http://tamok-push.hardmax.no"
    #expect(!broken.isValid)
  }

  /// The send key is a secret: never in a description, a dump or a log line.
  @Test func aRegistrationNeverPrintsItsSendKey() {
    let printed = "\(Self.registration) \(String(reflecting: Self.registration))"
    #expect(!printed.contains(Self.registration.sendKey))
    #expect(printed.contains(Self.registration.handle))
  }

  @Test func hostIdsAreRandomBase64URL() {
    let first = PushRelaySignature.newHostID()
    #expect(PushRelaySignature.isHostID(first))
    #expect(first.utf8.count == 22)
    #expect(first != PushRelaySignature.newHostID())
    #expect(!PushRelaySignature.isHostID("short"))
    #expect(!PushRelaySignature.isHostID("has spaces, sixteen+"))
  }

  @Test func errorCodesAreKeptOnlyWhenTheyLookLikeOne() {
    #expect(PushRelayError.code(in: Data(#"{"error":"clock-skew"}"#.utf8)) == "clock-skew")
    #expect(PushRelayError.code(in: Data(#"{"error":"Clock Skew!"}"#.utf8)) == nil)
    #expect(PushRelayError.code(in: Data("<html>".utf8)) == nil)
    #expect(PushRelayError.code(in: Data()) == nil)
  }

  // MARK: Frames

  static let clientFrames: [ClientFrame] = [.registerPushRelay(registration)]
  static let serverFrames: [ServerFrame] = [
    .pushRoute(.direct),
    .pushRoute(PushRoute(mode: .relay, relay: PushRelayOrigin.production, registered: true)),
  ]

  @Test func relayFramesMatchTheirGoldenFixtures() throws {
    try assertGolden(Self.clientFrames, file: "client-push-relay.v1.json")
    try assertGolden(Self.serverFrames, file: "server-push-route.v1.json")
    #expect(Self.serverFrames.allSatisfy { $0.seq == nil })
  }

  private func assertGolden<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: golden) == value)
    #expect(encoded == golden, "Encoded frame differs from \(file); re-record only for a deliberate protocol change")
  }
}
