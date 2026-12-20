import Foundation
@testable import TamokProtocol
import Testing

/// The Changes tab and commit box (TAM-23): `readChanges`, `readDiff`, `commit` and `push`, and the `changes`
/// and `fileDiff` answers. In their own file and fixtures so other protocol additions do not touch them.
@Suite(.timeLimit(.minutes(5)))
struct ChangesFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate
  static let session = "zmx:supa-0001"

  static let requests: [ClientFrame] = [
    .readChanges(requestId: "req-c1", sessionId: session),
    .readDiff(requestId: "req-c2", sessionId: session, path: "Sources/Config/Parser.swift"),
    .commit(
      requestId: "req-c3",
      sessionId: session,
      message: "refactor(config): split the parser",
      paths: ["Sources/Config/Parser.swift", "Sources/Config/Lexer.swift"],
      confirmDefaultBranch: false
    ),
    .push(requestId: "req-c4", sessionId: session, confirmDefaultBranch: false),
  ]

  static let changes = ServerFrame.changes(WorktreeChanges(
    sessionId: session,
    branch: "refactor/parser",
    upstream: BranchComparison(ref: "origin/refactor/parser", ahead: 2, behind: 0),
    defaultBranch: BranchComparison(ref: "origin/main", ahead: 5, behind: 1),
    files: [
      ChangedFile(path: "Sources/Config/Lexer.swift", status: .untracked),
      ChangedFile(path: "Sources/Config/Parser.swift", status: .modified, staged: true, additions: 40, deletions: 112),
      ChangedFile(path: "Sources/Config/Tokens.swift", originalPath: "Sources/Config/Token.swift", status: .renamed),
    ],
    pullRequest: PullRequestDetail(
      number: 134,
      title: "refactor(config): split the parser",
      state: .draft,
      checks: .failing,
      checkRuns: [
        PullRequestCheck(name: "swift", state: .failing),
        PullRequestCheck(name: "lint", state: .passing),
      ],
      baseBranch: "main",
      url: "https://github.com/example/api/pull/134"
    ),
    capturedAt: sampleDate
  ))

  static let diff = ServerFrame.fileDiff(FileDiff(
    sessionId: session,
    path: "Sources/Config/Parser.swift",
    lines: [
      DiffLine(kind: .meta, text: "diff --git a/Sources/Config/Parser.swift b/Sources/Config/Parser.swift"),
      DiffLine(kind: .hunk, text: "@@ -10,3 +10,3 @@ struct Parser {"),
      DiffLine(kind: .context, text: "  let source: String", oldLine: 10, newLine: 10),
      DiffLine(kind: .removed, text: "  var index = 0", oldLine: 11),
      DiffLine(kind: .added, text: "  var lexer: Lexer", newLine: 11),
    ]
  ))

  @Test func requestsMatchGoldenFile() throws {
    try GoldenFixture.assert(Self.requests, file: "client-changes.v1.json")
    // An older host cannot decode them but still finds the requestId and answers notSupported.
    for request in Self.requests {
      let data = try WireCoding.wireEncoder().encode(request)
      #expect(ClientFrame.requestId(inUndecodable: data)?.hasPrefix("req-c") == true)
    }
  }

  @Test func changesMatchGoldenFileAndHaveNoSeq() throws {
    try GoldenFixture.assert(Self.changes, file: "server-changes.v1.json")
    #expect(Self.changes.seq == nil)
  }

  @Test func fileDiffMatchesGoldenFileAndHasNoSeq() throws {
    try GoldenFixture.assert(Self.diff, file: "server-file-diff.v1.json")
    #expect(Self.diff.seq == nil)
  }

  /// New statuses from a newer host decode as `.unknown` instead of failing the whole frame.
  @Test func unknownEnumValuesDecodeAsUnknown() throws {
    let file = #"{"path":"a","status":"ignoredNew","staged":false}"#
    #expect(try WireCoding.decoder().decode(ChangedFile.self, from: Data(file.utf8)).status == .unknown)
    let check = #"{"name":"x","state":"queuedSomewhere"}"#
    #expect(try WireCoding.decoder().decode(PullRequestCheck.self, from: Data(check.utf8)).state == .unknown)
    let line = #"{"kind":"wordDiff","text":"x"}"#
    #expect(try WireCoding.decoder().decode(DiffLine.self, from: Data(line.utf8)).kind == .unknown)
  }

  @Test func writesAreBlockedByConflictsOrAnOperation() {
    var changes = WorktreeChanges(sessionId: "s", branch: "b", files: [], capturedAt: Self.sampleDate)
    #expect(!changes.blocksWrites)
    changes.conflicted = true
    #expect(changes.blocksWrites)
    changes.conflicted = false
    changes.operation = "rebase"
    #expect(changes.blocksWrites)
  }

  @Test func refusalCodesRoundTrip() throws {
    for code in [WireErrorCode.refused, .needsConfirmation] {
      let frame = ServerFrame.writeResult(requestId: "r", error: WireError(code: code, message: "m"))
      let data = try WireCoding.wireEncoder().encode(frame)
      #expect(try WireCoding.decoder().decode(ServerFrame.self, from: data) == frame)
    }
  }
}
