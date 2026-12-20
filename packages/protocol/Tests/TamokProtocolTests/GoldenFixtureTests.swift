import Foundation
@testable import TamokProtocol
import Testing

/// Golden fixtures are the wire contract between tamok-host and the apps.
/// Both sides decode the same files. Re-record with `TAMOK_RECORD_FIXTURES=1 swift test`
/// only for a deliberate protocol change, and review the diff.
@Suite(.timeLimit(.minutes(5)))
struct GoldenFixtureTests {
  static let fixtures = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Fixtures")

  static let sampleDate = Date(timeIntervalSince1970: 1_795_795_200) // 2026-11-27T16:00:00Z

  static let snapshot = ServerFrame.snapshot(
    seq: 7,
    sessions: [
      SessionSummary(
        id: "zmx:supa-0001",
        title: "Fix login redirect",
        agent: "claude",
        source: "zmx",
        cwd: "/Users/example/dev/app",
        state: .needsYou(reason: .permission),
        statusSource: .hook,
        updatedAt: sampleDate,
        repoRoot: "/Users/example/dev/app",
        branch: "fix/login",
        preview: "Claude wants to run: npm test",
        capabilities: [.readScreen, .readTranscript, .sendText, .sendKeys, .answerPermission],
        pendingPermission: permission
      ),
      SessionSummary(
        id: "herdr:pane-2",
        title: "Refactor parser",
        agent: "codex",
        source: "herdr",
        cwd: nil,
        state: .working,
        statusSource: .stateFile,
        updatedAt: sampleDate
      ),
    ]
  )

  static let permission = PermissionRequest(
    id: "perm-1",
    kind: .toolUse,
    tool: "Bash",
    summary: "Run npm test",
    detail: "npm test -- --watch=false",
    evidenceComplete: true,
    askedAt: sampleDate
  )

  static let hello = ClientFrame.hello(Hello(deviceId: "device-123", lastSeq: 6))

  static let clientWrites: [ClientFrame] = [
    .subscribe(sessionId: "zmx:supa-0001", transcript: true, screen: true),
    .sendText(requestId: "req-1", sessionId: "zmx:supa-0001", text: "Yes, go ahead"),
    .sendKey(requestId: "req-2", sessionId: "zmx:supa-0001", key: .shiftTab),
    .answerPermission(requestId: "req-3", sessionId: "zmx:supa-0001", permissionId: "perm-1", decision: .allow),
    .answerPermission(
      requestId: "req-4",
      sessionId: "zmx:supa-0001",
      permissionId: "perm-2",
      decision: .deny(message: "Not now")
    ),
    .registerPushToken(token: "abc123", environment: .sandbox),
  ]

  /// Push-related client frames (TAM-9, TAM-20), in their own file so other protocol additions do not
  /// touch it.
  static let clientPush: [ClientFrame] = [
    .registerPushToken(token: "0a1b2c3d4e5f", environment: .production),
    .viewing(sessionId: "zmx:supa-0001"),
    .viewing(sessionId: nil),
    .viewing(sessionId: nil, focusedTerminal: "zmx:supa-0001"),
    .requestTestPush(requestId: "req-5"),
  ]

  @Test func olderHostsReadDesktopFocusAsNoPhoneViewing() throws {
    enum PreviousFrame: Decodable { case viewing(sessionId: String?) }
    let data = try WireCoding.wireEncoder().encode(ClientFrame.viewing(sessionId: nil, focusedTerminal: "zmx:a"))
    let previous = try JSONDecoder().decode(PreviousFrame.self, from: data)
    if case let .viewing(sessionID) = previous {
      #expect(sessionID == nil)
    }
  }

  static let serverReplies: [ServerFrame] = [
    .transcript(
      sessionId: "zmx:supa-0001",
      entries: [
        TranscriptEntry(id: "t1", role: .user, text: "Fix the login redirect", timestamp: sampleDate),
        TranscriptEntry(id: "t2", role: .tool, text: "npm test", toolName: "Bash", timestamp: sampleDate),
        TranscriptEntry(
          id: "t3", role: .assistant, text: "Fixed the redirect.",
          timestamp: sampleDate.addingTimeInterval(97), turnDurationMs: 97000
        ),
      ],
      replace: true
    ),
    .screen(ScreenSnapshot(
      sessionId: "zmx:supa-0001",
      columns: 120,
      rows: 40,
      vt: "\u{1B}[1mok\u{1B}[0m",
      capturedAt: sampleDate
    )),
    .writeResult(requestId: "req-1", error: nil),
    .writeResult(requestId: "req-9", error: WireError(code: .stalePrompt, message: "The prompt changed")),
  ]

  /// Invented numbers; real earnings never go into a fixture.
  static let earnings: [ServerFrame] = [
    .earnings(Earnings(
      currency: "NOK",
      todayAmount: 4321.5,
      weekAmount: 18250.25,
      monthAmount: 61000,
      currentHourlyRate: 1500,
      activeRepoCount: 2,
      asOf: sampleDate,
      daemonReachable: true,
      perClient: [.init(name: "Studio", amount: 4321.5, currency: "NOK", hours: 3, currentHourlyRate: 1500)],
      hoursToday: 4,
      hoursWeek: 15,
      perRepo: .init(
        today: [.init(name: "app", hours: 3, amounts: ["NOK": 4321.5]), .init(name: "notes", hours: 1, amounts: [:])],
        week: [.init(name: "app", hours: 14, amounts: ["NOK": 18250.25])]
      ),
      activeRepos: [.init(name: "app", clientName: "Studio", currency: "NOK", hourlyRate: 1500)]
    )),
    .earnings(Earnings(
      currency: "NOK",
      todayAmount: 0,
      weekAmount: 0,
      monthAmount: 0,
      currentHourlyRate: 0,
      activeRepoCount: 0,
      asOf: sampleDate,
      daemonReachable: false
    )),
    .earningsUnsupported(apiVersion: 2),
  ]

  static let pairing = PairResponse(deviceId: "device-123", token: "example-token", hostName: "example-mac")

  /// TAM-30: a pairing reply from a host that hands out push preview keys, and the frame that gives an
  /// already-paired device its key. The key is a fixed example, never a real one.
  static let examplePushKey = PushPreviewKey(keyData: Data(repeating: 7, count: 32))
  static let pairingWithPushKey = PairResponse(
    deviceId: "device-123",
    token: "example-token",
    hostName: "example-mac",
    pushKey: examplePushKey
  )
  static let pushKeyFrame = ServerFrame.pushKey(examplePushKey)

  @Test func snapshotFrameMatchesGoldenFile() throws {
    try assertGolden(Self.snapshot, file: "server-snapshot.v1.json")
  }

  @Test func olderApprovalWithoutEvidenceFlagRequiresMacReview() throws {
    let json = Data(#"""
    {"id":"p","kind":"toolUse","tool":"Edit","summary":"Edit notes","detail":"preview","choices":[],
     "askedAt":"2026-11-27T16:00:00Z"}
    """#.utf8)
    let permission = try WireCoding.decoder().decode(PermissionRequest.self, from: json)
    #expect(permission.evidenceComplete == nil && permission.requiresMacReview)
  }

  @Test func helloMatchesGoldenFile() throws {
    try assertGolden(Self.hello, file: "client-hello.v1.json")
  }

  @Test func clientWritesMatchGoldenFile() throws {
    try assertGolden(Self.clientWrites, file: "client-writes.v1.json")
  }

  @Test func clientPushFramesMatchGoldenFile() throws {
    try assertGolden(Self.clientPush, file: "client-push.v1.json")
  }

  @Test func pushReferenceIsAStableHexPrefix() {
    let reference = PushReference.forSession("zmx:supa-0001")
    #expect(reference.count == PushReference.length)
    #expect(reference == PushReference.forSession("zmx:supa-0001"))
    #expect(reference != PushReference.forSession("zmx:supa-0002"))
    #expect(PushReference.isValid(reference))
    #expect(!PushReference.isValid(reference.uppercased()))
    #expect(!PushReference.isValid("zmx:supa-0001"))
    #expect(!PushReference.isValid(reference + "0"))
  }

  @Test func olderClientsCanReadAnAnswerWithTurnDuration() throws {
    struct LegacyEntry: Decodable {
      let id: String
      let role: TranscriptEntry.Role
      let text: String
      let timestamp: Date?
    }
    let answer = TranscriptEntry(
      id: "a", role: .assistant, text: "Fixed.", timestamp: Self.sampleDate, turnDurationMs: 97000
    )
    let legacy = try WireCoding.decoder().decode(LegacyEntry.self, from: WireCoding.wireEncoder().encode(answer))
    #expect(legacy.id == answer.id && legacy.role == answer.role)
    #expect(legacy.text == answer.text && legacy.timestamp == answer.timestamp)
  }

  @Test func serverRepliesMatchGoldenFile() throws {
    try assertGolden(Self.serverReplies, file: "server-replies.v1.json")
  }

  @Test func earningsFramesMatchGoldenFile() throws {
    try assertGolden(Self.earnings, file: "server-earnings.v1.json")
  }

  /// The earnings frame was added to v1 without a version bump. An app that predates it must fail to
  /// decode it as a whole frame (and skip it), never misread it as another frame.
  @Test func unknownFrameKindsFailToDecodeRatherThanMisread() {
    let future = Data(#"{"somethingNew":{"_0":{"value":1}}}"#.utf8)
    #expect(throws: DecodingError.self) { try WireCoding.decoder().decode(ServerFrame.self, from: future) }
    #expect(Self.earnings[0].seq == nil)
  }

  @Test func pairResponseMatchesGoldenFile() throws {
    try assertGolden(Self.pairing, file: "pair-response.v1.json")
  }

  @Test func pairResponseWithPushKeyMatchesGoldenFile() throws {
    try assertGolden(Self.pairingWithPushKey, file: "pair-response-push-key.v1.json")
  }

  @Test func pushKeyFrameMatchesGoldenFile() throws {
    try assertGolden(Self.pushKeyFrame, file: "server-push-key.v1.json")
    #expect(Self.pushKeyFrame.seq == nil)
  }

  /// An app that predates TAM-30 still decodes a pairing reply that carries a push key.
  @Test func aPairResponseWithoutPushKeyStillDecodes() throws {
    let old = Data(#"{"deviceId":"d","hostName":"h","token":"t"}"#.utf8)
    #expect(try WireCoding.decoder().decode(PairResponse.self, from: old).pushKey == nil)
  }

  @Test func seqIsOnlyOnSessionListFrames() {
    #expect(Self.snapshot.seq == 7)
    #expect(ServerFrame.sessionRemoved(seq: 9, id: "x").seq == 9)
    #expect(ServerFrame.pong(nonce: 1).seq == nil)
  }

  @Test func truncateMarksTheCut() {
    #expect(WireLimits.truncate("abcdef", to: 4) == "abc…")
    #expect(WireLimits.truncate("abc", to: 4) == "abc")
  }

  private func assertGolden<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = Self.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try FileManager.default.createDirectory(at: Self.fixtures, withIntermediateDirectories: true)
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: golden) == value)
    #expect(encoded == golden, "Encoded frame differs from \(file); re-record only for a deliberate protocol change")
  }
}
