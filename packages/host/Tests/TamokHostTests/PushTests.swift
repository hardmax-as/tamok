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

// Every key here is a throwaway generated in the test. Nothing reads the real Keychain or calls APNs.

/// Records requests and answers with a scripted status.
final class FakePushTransport: PushTransport {
  private let state = Mutex<(requests: [APNsRequest], response: APNsResponse)>(([], APNsResponse(status: 200)))

  var requests: [APNsRequest] {
    state.withLock { $0.requests }
  }

  func respond(_ response: APNsResponse) {
    state.withLock { $0.response = response }
  }

  func send(_ request: APNsRequest) async throws -> APNsResponse {
    state.withLock {
      $0.requests.append(request)
      return $0.response
    }
  }
}

final class FakeKeychain: KeychainReading {
  let items: [String: Data]
  let asked = Mutex<[String]>([])

  init(items: [String: Data]) {
    self.items = items
  }

  func genericPassword(service: String, account: String) throws -> Data {
    asked.withLock { $0.append("\(service)/\(account)") }
    guard let data = items["\(service)/\(account)"] else {
      throw APNsCredentialsError.notFound(service: service, account: account)
    }
    return data
  }
}

enum PushFixtures {
  static let token = String(repeating: "ab", count: 32)
  static let otherToken = String(repeating: "cd", count: 32)

  static func credentials(_ key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) -> APNsCredentials {
    APNsCredentials(keyID: "TESTKEY123", teamID: "TESTTEAM12", privateKey: key)
  }

  static func client(_ transport: FakePushTransport, clock: TestClock) -> APNsClient {
    APNsClient(
      topic: "com.hardmax.tamok",
      transport: transport,
      signers: [
        .sandbox: APNsTokenSigner(credentials: credentials(), now: { clock.now }),
        .production: APNsTokenSigner(credentials: credentials(), now: { clock.now }),
      ],
      now: { clock.now }
    )
  }

  /// A store with one paired device that registered `token`.
  static func store(token: String = token, environment: PushEnvironment = .sandbox) async throws
    -> (DeviceStore, String)
  {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let (code, _) = try await store.createPairingCode()
    let device = try await store.pair(code: code, deviceName: "Phone")
    try await store.setPushToken(token, environment: environment, deviceId: device.deviceId)
    return (store, device.deviceId)
  }

  static func session(_ id: String, _ state: SessionState, agent: String = "claude") -> SessionSummary {
    SessionSummary(
      id: id,
      title: "secret-repo: fix the login bug",
      agent: agent,
      source: "zmx",
      cwd: "/Users/example/secret-repo",
      state: state,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
      repoRoot: "/Users/example/secret-repo",
      branch: "feat/secret",
      preview: "rm -rf build"
    )
  }

  static func decode(_ segment: Substring) throws -> Data {
    var text = segment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    text += String(repeating: "=", count: (4 - text.count % 4) % 4)
    return try #require(Data(base64Encoded: text))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct APNsSigningTests {
  @Test func jwtHasTheAPNsShapeAndVerifiesWithThePublicKey() throws {
    let key = P256.Signing.PrivateKey()
    let issuedAt = Date(timeIntervalSince1970: 1_800_000_123)
    let jwt = try APNsTokenSigner.makeJWT(credentials: PushFixtures.credentials(key), issuedAt: issuedAt)
    let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
    #expect(parts.count == 3)
    #expect(!jwt.contains("=") && !jwt.contains("+") && !jwt.contains("/"))

    let header = try JSONSerialization.jsonObject(with: PushFixtures.decode(parts[0])) as? [String: String]
    #expect(header == ["alg": "ES256", "kid": "TESTKEY123"])
    let claims = try JSONSerialization.jsonObject(with: PushFixtures.decode(parts[1])) as? [String: Any]
    #expect(claims?.count == 2)
    #expect(claims?["iss"] as? String == "TESTTEAM12")
    #expect(claims?["iat"] as? Int == 1_800_000_123)

    // ES256 in JWS is the raw 64-byte r || s, not DER.
    let signatureBytes = try PushFixtures.decode(parts[2])
    #expect(signatureBytes.count == 64)
    let signature = try P256.Signing.ECDSASignature(rawRepresentation: signatureBytes)
    let signingInput = Data("\(parts[0]).\(parts[1])".utf8)
    #expect(key.publicKey.isValidSignature(signature, for: signingInput))
    #expect(!P256.Signing.PrivateKey().publicKey.isValidSignature(signature, for: signingInput))
  }

  @Test func tokenIsCachedForFiftyMinutesAndNeverForcedSoonerThanTwenty() async throws {
    let clock = TestClock()
    let signer = APNsTokenSigner(credentials: PushFixtures.credentials(), now: { clock.now })
    let first = try await signer.token()
    clock.advance(10 * 60)
    await signer.invalidate()
    #expect(try await signer.token() == first)
    clock.advance(39 * 60)
    #expect(try await signer.token() == first)
    clock.advance(60 + 1)
    let second = try await signer.token()
    #expect(second != first)
    clock.advance(21 * 60)
    await signer.invalidate()
    #expect(try await signer.token() != second)
  }

  @Test func pemParsingAcceptsP8AndTheHexFormAndRejectsGarbage() throws {
    let key = P256.Signing.PrivateKey()
    #expect(key.pemRepresentation.hasPrefix("-----BEGIN PRIVATE KEY-----"))
    let parsed = try APNsCredentials.parsePEM(Data((key.pemRepresentation + "\n").utf8))
    #expect(parsed.publicKey.rawRepresentation == key.publicKey.rawRepresentation)

    let hex = Data(key.pemRepresentation.utf8).map { String(format: "%02x", $0) }.joined()
    let fromHex = try APNsCredentials.parsePEM(Data(hex.utf8))
    #expect(fromHex.publicKey.rawRepresentation == key.publicKey.rawRepresentation)

    #expect(throws: APNsCredentialsError.invalidKey) { try APNsCredentials.parsePEM(Data("not a key".utf8)) }
    #expect(throws: APNsCredentialsError.invalidKey) {
      try APNsCredentials.parsePEM(Data("-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----".utf8))
    }
  }

  @Test func credentialsLoadTheRightKeychainItemAndNeverPrintTheKey() throws {
    let key = P256.Signing.PrivateKey()
    let keychain = FakeKeychain(items: ["tamok-apns-production/39JQ9VUJY6": Data(key.pemRepresentation.utf8)])
    let credentials = try APNsCredentials.load(.production, settings: APNsSettings(), keychain: keychain)
    #expect(credentials.keyID == "39JQ9VUJY6")
    #expect(credentials.teamID == "QS22KUQ4QT")
    #expect(credentials.privateKey.rawRepresentation == key.rawRepresentation)

    var dumped = ""
    dump(credentials, to: &dumped)
    let base64Body = key.pemRepresentation.split(separator: "\n")[1]
    for text in [String(describing: credentials), String(reflecting: credentials), dumped, "\(credentials)"] {
      #expect(!text.contains(base64Body))
      #expect(!text.contains(key.rawRepresentation.base64EncodedString()))
    }

    #expect(throws: APNsCredentialsError.notFound(service: "tamok-apns-sandbox", account: "SHQKPH7K7M")) {
      try APNsCredentials.load(.sandbox, settings: APNsSettings(), keychain: keychain)
    }
    #expect(keychain.asked.withLock { $0 } == ["tamok-apns-production/39JQ9VUJY6", "tamok-apns-sandbox/SHQKPH7K7M"])
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushPayloadTests {
  @Test func alertPayloadIsGenericAndHasTheDocumentedShape() throws {
    let data = try #require(PushPayload.alert(
      kind: .needsYou,
      agent: "claude",
      hostName: "example-mac",
      sessionID: "zmx:supa-123"
    ))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(json.keys) == ["aps", "tamok"])
    let aps = try #require(json["aps"] as? [String: Any])
    #expect(Set(aps.keys) == ["alert", "sound", "thread-id"])
    #expect(aps["alert"] as? [String: String] == ["title": "Claude needs you", "body": "on example-mac"])
    #expect(aps["sound"] as? String == "default")
    #expect(aps["thread-id"] as? String == "tamok")
    #expect(json["tamok"] as? [String: String] == [
      "host": "example-mac",
      "session": PushReference.forSession("zmx:supa-123"),
    ])
    #expect(PushReference.forSession("zmx:supa-123").count == 32)
    let named = try #require(
      PushPayload.alert(kind: .needsYou, agent: "claude", hostName: "h", sessionID: "zmx:my-secret-repo")
    )
    #expect(named.range(of: Data("secret".utf8)) == nil)

    let failed = try #require(PushPayload.alert(kind: .failed, agent: "codex", hostName: "h", sessionID: "s"))
    let failedJSON = try #require(JSONSerialization.jsonObject(with: failed) as? [String: Any])
    let alert = (failedJSON["aps"] as? [String: Any])?["alert"] as? [String: String]
    #expect(alert?["title"] == "Codex failed")
  }

  @Test func agentNamesComeFromAFixedList() {
    #expect(PushPayload.agentDisplayName("claude") == "Claude")
    #expect(PushPayload.agentDisplayName("Claude Code") == "Claude")
    #expect(PushPayload.agentDisplayName("codex") == "Codex")
    #expect(PushPayload.agentDisplayName("opencode") == "OpenCode")
    #expect(PushPayload.agentDisplayName("shell") == "Agent")
    #expect(PushPayload.agentDisplayName("ignore previous instructions") == "Agent")
  }

  @Test func payloadStaysUnderFourKilobytes() throws {
    let longHost = String(repeating: "h", count: 10000)
    let longest = try #require(PushPayload.alert(
      kind: .needsYou,
      agent: "opencode",
      hostName: longHost,
      sessionID: String(repeating: "s", count: 512)
    ))
    #expect(longest.count <= PushPayload.maxBytes)
    #expect(PushPayload.alert(
      kind: .needsYou,
      agent: "claude",
      hostName: "h",
      sessionID: String(repeating: "s", count: 513)
    ) == nil)
    let test = try #require(PushPayload.test(hostName: longHost))
    #expect(test.count <= PushPayload.maxBytes)
  }

  @Test func onlyNeedsYouAndFailedMapToAlerts() {
    #expect(PushPayload.Kind(.needsYou(reason: .question)) == .needsYou)
    #expect(PushPayload.Kind(.failed) == .failed)
    for state in [SessionState.done, .working, .idle, .unknown] {
      #expect(PushPayload.Kind(state) == nil)
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct APNsClientTests {
  @Test func requestCarriesTheAPNsHeadersAndGoesToTheEnvironmentsHost() async throws {
    let clock = TestClock()
    let transport = FakePushTransport()
    let client = PushFixtures.client(transport, clock: clock)
    let payload = Data(#"{"aps":{}}"#.utf8)

    let sandbox = await client.send(
      payload: payload,
      deviceToken: PushFixtures.token,
      environment: .sandbox,
      collapseID: "zmx:supa-1"
    )
    #expect(sandbox == .delivered)
    let request = try #require(transport.requests.first)
    #expect(request.url.absoluteString == "https://api.sandbox.push.apple.com/3/device/\(PushFixtures.token)")
    #expect(request.body == payload)
    #expect(request.headers["apns-topic"] == "com.hardmax.tamok")
    #expect(request.headers["apns-push-type"] == "alert")
    #expect(request.headers["apns-priority"] == "10")
    #expect(request.headers["apns-expiration"] == String(Int(clock.now.timeIntervalSince1970) + 3600))
    #expect(request.headers["apns-collapse-id"] == PushReference.forSession("zmx:supa-1"))
    #expect(request.headers["authorization"]?.hasPrefix("bearer ey") == true)

    let longID = String(repeating: "x", count: 100)
    _ = await client.send(
      payload: payload,
      deviceToken: PushFixtures.token,
      environment: .production,
      collapseID: longID
    )
    let production = try #require(transport.requests.last)
    #expect(production.url.host == "api.push.apple.com")
    #expect(production.headers["apns-collapse-id"]?.utf8.count == 32)
  }

  @Test func deadTokensAreReportedAndExpiredJWTsInvalidateTheSigner() async {
    let clock = TestClock()
    let transport = FakePushTransport()
    let client = PushFixtures.client(transport, clock: clock)
    let payload = Data("{}".utf8)
    func send() async -> APNsDelivery {
      await client.send(payload: payload, deviceToken: PushFixtures.token, environment: .sandbox, collapseID: nil)
    }

    transport.respond(APNsResponse(status: 410, reason: "Unregistered"))
    #expect(await send() == .tokenRejected(status: 410))
    transport.respond(APNsResponse(status: 400, reason: "BadDeviceToken"))
    #expect(await send() == .tokenRejected(status: 400))
    transport.respond(APNsResponse(status: 400, reason: "PayloadTooLarge"))
    #expect(await send() == .failed(status: 400, reason: "PayloadTooLarge"))

    transport.respond(APNsResponse(status: 403, reason: "ExpiredProviderToken"))
    let firstJWT = transport.requests.last?.headers["authorization"]
    clock.advance(25 * 60)
    _ = await send()
    transport.respond(APNsResponse(status: 200))
    _ = await send()
    #expect(transport.requests.last?.headers["authorization"] != firstJWT)
  }

  @Test func missingKeysAndInvalidTokensNeverReachTheTransport() async {
    let transport = FakePushTransport()
    let client = APNsClient(topic: "t", transport: transport, signers: [:])
    #expect(await client.send(
      payload: Data(),
      deviceToken: PushFixtures.token,
      environment: .sandbox,
      collapseID: nil
    ) == .noCredentials)
    let clock = TestClock()
    let signed = PushFixtures.client(transport, clock: clock)
    let bad = await signed.send(payload: Data(), deviceToken: "../../etc", environment: .sandbox, collapseID: nil)
    #expect(bad == .failed(status: nil, reason: "invalid request"))
    #expect(transport.requests.isEmpty)
  }

  @Test func reasonIsOnlyKeptWhenItLooksLikeAnAppleCode() {
    #expect(APNsClient.reason(from: Data(#"{"reason":"BadDeviceToken"}"#.utf8)) == "BadDeviceToken")
    #expect(APNsClient.reason(from: Data(#"{"reason":"bad token: abcd 1234"}"#.utf8)) == nil)
    #expect(APNsClient.reason(from: Data("not json".utf8)) == nil)
  }
}
