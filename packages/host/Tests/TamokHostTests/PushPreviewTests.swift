import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PushPreviewPayloadTests {
  static let key = PushPreviewKey.generate()
  static let content = PushPreviewContent(title: "Claude needs you · tamok", body: "Bash: npm test")

  static func message(preview: PushPreviewContent? = content) throws -> PushMessage {
    try #require(PushPayload.alertMessage(
      kind: .needsYou,
      agent: "claude",
      hostName: "example-mac",
      sessionID: "zmx:supa-123",
      preview: preview
    ))
  }

  static func json(_ data: Data) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  static func envelope(_ data: Data) throws -> PushPreviewEnvelope? {
    let tamok = try #require(json(data)["tamok"] as? [String: Any])
    guard let preview = tamok["preview"] else { return nil }
    return try JSONDecoder().decode(PushPreviewEnvelope.self, from: JSONSerialization.data(withJSONObject: preview))
  }

  @Test func theSealedPreviewSitsNextToTheGenericFallbackAlert() throws {
    let data = try #require(Self.message().payload(for: Self.key))
    let aps = try #require(Self.json(data)["aps"] as? [String: Any])
    #expect(aps["alert"] as? [String: String] == ["title": "Claude needs you", "body": "on example-mac"])
    #expect(aps["mutable-content"] as? Int == 1)
    let tamok = try #require(Self.json(data)["tamok"] as? [String: Any])
    #expect(tamok["session"] as? String == PushReference.forSession("zmx:supa-123"))
    let envelope = try #require(try Self.envelope(data))
    #expect(envelope.keyId == Self.key.id)
    #expect(PushPreviewCrypto.open(envelope, with: Self.key) == Self.content)
    // Everything outside the sealed box is plaintext and must not carry the preview. The box itself is
    // random base64, which can contain "npm" by chance, so it is removed before the check.
    var outer = try Self.json(data)
    var outerTamok = try #require(outer["tamok"] as? [String: Any])
    outerTamok.removeValue(forKey: "preview")
    outer["tamok"] = outerTamok
    let text = try #require(String(bytes: JSONSerialization.data(withJSONObject: outer), encoding: .utf8))
    #expect(!text.contains("npm") && !text.contains("tamok ") && !text.contains("·"))
  }

  @Test func disabledPreviewsCarryOnlyGenericTextAndTheEncryptedActionBinding() throws {
    var row = PushPreviewTextTests.session(
      .needsYou(reason: .permission),
      permission: PushPreviewTextTests.permission(
        .toolUse,
        tool: "Bash",
        detail: "private command"
      )
    )
    row.pendingPermission?.id = "hook-private"
    row.capabilities.insert(.answerPermission)
    let binding = try #require(PushActionBinding(row))
    let message = try #require(PushPayload.alertMessage(
      kind: .needsYou,
      agent: row.agent,
      hostName: "Mac",
      sessionID: row.id,
      action: binding
    ))
    let bytes = try #require(message.payload(for: Self.key))
    let envelope = try #require(try Self.envelope(bytes))
    let opened = try #require(PushPreviewCrypto.open(envelope, with: Self.key))
    #expect(opened.title == "Claude needs you" && opened.body == "on Mac" && opened.action == binding)
    let outer = try #require(String(data: bytes, encoding: .utf8))
    #expect(!outer.contains("hook-private"))
    #expect(try Self.envelope(#require(message.payload(for: nil))) == nil)
    let relay = try Self.json(#require(message.relayBody(for: Self.key)))
    let sealed = try #require(relay["preview"])
    let relayBox = try JSONDecoder().decode(
      PushPreviewEnvelope.self,
      from: JSONSerialization.data(withJSONObject: sealed)
    )
    #expect(PushPreviewCrypto.open(relayBox, with: Self.key) == opened)
  }

  @Test func withoutAKeyOrPreviewThePayloadIsTheGenericOne() throws {
    let generic = try #require(PushPayload.alert(
      kind: .needsYou,
      agent: "claude",
      hostName: "example-mac",
      sessionID: "zmx:supa-123"
    ))
    #expect(try Self.message().payload(for: nil) == generic)
    let privateAlert = try #require(Self.message(preview: nil).payload(for: Self.key))
    #expect(try Self.envelope(privateAlert) == nil)
    let addressed = try #require(Self.json(privateAlert)["aps"] as? [String: Any])
    #expect(addressed["alert"] as? [String: String] == ["title": "Claude needs you", "body": "on example-mac"])
    let broken = PushPreviewKey(id: Self.key.id, key: "AAAA")
    #expect(try Self.message().payload(for: broken) == generic)
    let aps = try #require(Self.json(generic)["aps"] as? [String: Any])
    #expect(aps["mutable-content"] == nil)
  }

  @Test func theLargestEncryptedPayloadStaysUnderFourKilobytes() throws {
    let worst = PushPreviewContent(
      title: String(repeating: "👩‍💻\u{0007}\"", count: 500),
      body: String(repeating: "😀\\\u{0001}", count: 5000)
    )
    let message = try #require(PushPayload.alertMessage(
      kind: .needsYou,
      agent: "opencode",
      hostName: String(repeating: "h", count: 10000),
      sessionID: String(repeating: "s", count: 512),
      preview: worst
    ))
    let data = try #require(message.payload(for: Self.key))
    #expect(data.count <= PushPayload.maxBytes)
    #expect(try Self.envelope(data) != nil, "the worst case must still carry the preview")
  }

  @Test func theTestPushCarriesAnEncryptedPreviewToo() throws {
    let message = try #require(PushPayload.testMessage(hostName: "example-mac", preview: true))
    let data = try #require(message.payload(for: Self.key))
    let opened = try PushPreviewCrypto.open(#require(try Self.envelope(data)), with: Self.key)
    #expect(opened?.title == "Tamok test")
    #expect(opened?.body.contains("example-mac") == true)
    let plain = try #require(PushPayload.testMessage(hostName: "example-mac", preview: false))
    #expect(plain.payload(for: Self.key) == PushPayload.test(hostName: "example-mac"))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushPreviewTextTests {
  static func session(
    _ state: SessionState,
    preview: String? = "I fixed the redirect. Want me to run the tests?",
    permission: PermissionRequest? = nil,
    repoRoot: String? = "/Users/example/dev/tamok",
    cwd: String? = "/Users/example/dev/tamok-wt/feature"
  ) -> SessionSummary {
    SessionSummary(
      id: "zmx:supa-1",
      title: "Fix login redirect",
      agent: "claude",
      source: "zmx",
      cwd: cwd,
      state: state,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
      repoRoot: repoRoot,
      preview: preview,
      pendingPermission: permission
    )
  }

  static func permission(_ kind: PermissionRequest.Kind, tool: String, detail: String) -> PermissionRequest {
    PermissionRequest(
      id: "p1",
      kind: kind,
      tool: tool,
      summary: "Run a command",
      detail: detail,
      askedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
  }

  func content(_ kind: PushPayload.Kind, _ session: SessionSummary) -> PushPreviewContent {
    PushPreviewText.content(kind: kind, session: session, hostName: "example-mac")
  }

  @Test func titleNamesTheAgentWhatHappenedAndTheRepo() {
    #expect(content(.needsYou, Self.session(.needsYou(reason: .input))).title == "Claude needs you · tamok")
    #expect(content(.failed, Self.session(.failed, repoRoot: nil)).title == "Claude failed · feature")
    #expect(content(.done, Self.session(.idle, repoRoot: nil, cwd: nil)).title == "Claude is done · Fix login redirect")
  }

  @Test func bodyIsTheLastAssistantMessage() {
    let body = content(.needsYou, Self.session(.needsYou(reason: .input))).body
    #expect(body == "I fixed the redirect. Want me to run the tests?")
  }

  @Test func aPermissionPromptShowsToolAndCommand() {
    let toolUse = Self.permission(.toolUse, tool: "Bash", detail: "npm test -- --watch=false")
    #expect(content(.needsYou, Self.session(.needsYou(reason: .permission), permission: toolUse)).body
      == "Bash: npm test -- --watch=false")
    let question = Self.permission(.question, tool: "AskUserQuestion", detail: "Which database?")
    #expect(content(.needsYou, Self.session(.needsYou(reason: .question), permission: question)).body
      == "Which database?")
  }

  @Test func terminalEscapesAndControlCharactersAreStrippedAndTheBodyIsCapped() {
    let noisy = "\u{1B}[31mred\u{1B}[0m\tline\none\u{0007}\r\n  " + String(repeating: "x", count: 500)
    let body = content(.failed, Self.session(.failed, preview: noisy)).body
    #expect(body.hasPrefix("red line one xxx"))
    #expect(body.count <= PushPreviewText.maxBodyCharacters)
    #expect(body.hasSuffix("…"))
    #expect(!body.unicodeScalars.contains { $0.properties.generalCategory == .control })
  }

  @Test func anEmptyBodyFallsBackToTheHost() {
    #expect(content(.needsYou, Self.session(.needsYou(reason: .input), preview: "  \u{1B}[0m "))
      .body == "on example-mac")
    #expect(content(.needsYou, Self.session(.needsYou(reason: .input), preview: nil)).body == "on example-mac")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushPreviewNotifierTests {
  struct Harness {
    let notifier: PushNotifier
    let transport: FakePushTransport
    let key: PushPreviewKey
  }

  func harness(pushPreview: Bool) async throws -> Harness {
    let (store, device) = try await PushFixtures.store()
    let key = try #require(try await store.pushPreviewKey(deviceId: device))
    let transport = FakePushTransport()
    let notifier = PushNotifier(
      hostName: "example-mac",
      sender: PushSender(devices: store, client: PushFixtures.client(transport, clock: TestClock())),
      pushPreview: pushPreview,
      log: { _ in }
    )
    return Harness(notifier: notifier, transport: transport, key: key)
  }

  @Test func eachDeviceGetsThePreviewSealedWithItsOwnKey() async throws {
    let harness = try await harness(pushPreview: true)
    let (notifier, transport, key) = (harness.notifier, harness.transport, harness.key)
    await notifier.handle(.snapshot(seq: 0, sessions: []))
    await notifier.handle(.sessionUpdated(seq: 1, session: PushFixtures.session("a", .needsYou(reason: .input))))
    let body = try #require(transport.requests.first?.body)
    let envelope = try #require(try PushPreviewPayloadTests.envelope(body))
    let opened = try #require(PushPreviewCrypto.open(envelope, with: key))
    #expect(opened == PushPreviewContent(title: "Claude needs you · secret-repo", body: "rm -rf build"))
    let text = try #require(String(bytes: body, encoding: .utf8))
    #expect(!text.contains("secret") && !text.contains("rm -rf"))
  }

  @Test func pushPreviewFalseSendsOnlyTheGenericAlert() async throws {
    let harness = try await harness(pushPreview: false)
    let (notifier, transport) = (harness.notifier, harness.transport)
    await notifier.handle(.snapshot(seq: 0, sessions: []))
    await notifier.handle(.sessionUpdated(seq: 1, session: PushFixtures.session("a", .needsYou(reason: .input))))
    let body = try #require(transport.requests.first?.body)
    #expect(try PushPreviewPayloadTests.envelope(body) == nil)
    let aps = try #require(PushPreviewPayloadTests.json(body)["aps"] as? [String: Any])
    #expect(aps["mutable-content"] == nil)
    let reference = PushReference.forSession("a")
    #expect(aps["filter-criteria"] as? String == PushReference.focus(
      pairingKeyID: harness.key.id,
      sessionReference: reference
    ))
    #expect(aps["alert"] as? [String: String] == ["title": "Claude needs you", "body": "on example-mac"])
    let routing = try #require(PushPreviewPayloadTests.json(body)["tamok"] as? [String: String])
    #expect(routing == ["host": "example-mac", "session": reference])
  }

  @Test func pushPreviewIsOnByDefaultAndTurnsOffInConfig() throws {
    let directory = try makeTempDirectory()
    #expect(HostConfig(dataDirectory: directory).pushPreview)
    #expect(try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path]).pushPreview)
    try Data(#"{"pushEnabled": true, "pushPreview": false}"#.utf8)
      .write(to: directory.appendingPathComponent("config.json"))
    #expect(try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path]).pushPreview == false)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct SimulatorPreviewCommandTests {
  @Test func simPreviewPrintsAnEnvelopeSealedWithThePublicSimulatorKey() throws {
    #expect(try TamokCommandLine.parse(["sim-preview", "Claude needs you · tamok", "Bash: ls"])
      == .simPreview(title: "Claude needs you · tamok", body: "Bash: ls"))
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["sim-preview", "only"]) }
    let json = try #require(TamokCommandLine.simulatorPreview(title: "T", body: "B"))
    let envelope = try JSONDecoder().decode(PushPreviewEnvelope.self, from: Data(json.utf8))
    #expect(PushPreviewCrypto.open(envelope, with: .simulatorTest) == PushPreviewContent(title: "T", body: "B"))
    #expect(!json.contains("\n"))
  }
}

/// Over the real WebSocket: a new pairing gets its key in the reply; an already-paired device gets it
/// after `registerPushToken`.
@Suite(.timeLimit(.minutes(5)))
struct PushPreviewKeyOverTheWireTests {
  @Test func pairingAndRegisteringATokenHandTheDeviceItsKey() async throws {
    let host = try await TestHost.start()
    let paired = try await host.pairDevice()
    let fromPairing = try #require(paired.pushKey)
    #expect(fromPairing.isValid)
    let persisted = try await host.runtime.devices.pushPreviewKey(deviceId: paired.deviceId) == fromPairing
    #expect(persisted)

    let client = host.connect(token: paired.token)
    try await client.hello(deviceId: paired.deviceId)
    try await client.send(.registerPushToken(token: PushFixtures.token, environment: .sandbox))
    let sent = try await client.receive { frame -> PushPreviewKey? in
      if case let .pushKey(key) = frame {
        return key
      }
      return nil
    }
    let sameKey = sent == fromPairing
    #expect(sameKey)
    client.close()
    await host.stop()
  }
}
