import Foundation
@testable import TamokProtocol
import Testing

/// The Changes tab's "Whole PR" view (TAM-54): `readBranchDiff` and its `branchDiff` answer, in their own
/// fixtures so the TAM-23 Changes fixtures stay as they were.
@Suite(.timeLimit(.minutes(5)))
struct BranchDiffFixtureTests {
  static let session = ChangesFixtureTests.session

  static let request = ClientFrame.readBranchDiff(requestId: "req-b1", sessionId: session)

  static let answer = ServerFrame.branchDiff(BranchDiff(
    sessionId: session,
    branch: "refactor/parser",
    baseRef: "origin/main",
    mergeBase: "4f1c2a9e0b7d",
    commits: 3,
    files: [
      BranchDiffFile(
        file: ChangedFile(path: "Sources/Config/Parser.swift", status: .modified, additions: 1, deletions: 1),
        lines: [
          DiffLine(kind: .meta, text: "diff --git a/Sources/Config/Parser.swift b/Sources/Config/Parser.swift"),
          DiffLine(kind: .hunk, text: "@@ -11 +11 @@ struct Parser {"),
          DiffLine(kind: .removed, text: "  var index = 0", oldLine: 11),
          DiffLine(kind: .added, text: "  var lexer: Lexer", newLine: 11),
        ]
      ),
      BranchDiffFile(
        file: ChangedFile(path: "Resources/logo.png", status: .added),
        lines: [DiffLine(kind: .meta, text: "Binary files /dev/null and b/Resources/logo.png differ")],
        binary: true
      ),
    ],
    totalFiles: 4,
    truncated: true,
    capturedAt: GoldenFixtureTests.sampleDate
  ))

  @Test func requestMatchesGoldenFileAndAnOlderHostFindsItsRequestId() throws {
    try GoldenFixture.assert(Self.request, file: "client-read-branch-diff.v1.json")
    let data = try WireCoding.wireEncoder().encode(Self.request)
    #expect(ClientFrame.requestId(inUndecodable: data) == "req-b1")
  }

  @Test func answerMatchesGoldenFileAndHasNoSeq() throws {
    try GoldenFixture.assert(Self.answer, file: "server-branch-diff.v1.json")
    #expect(Self.answer.seq == nil)
    guard case let .branchDiff(diff) = Self.answer else {
      Issue.record("expected a branchDiff frame")
      return
    }
    #expect(diff.lineCount == 5)
    #expect(diff.files.map(\.id) == ["Sources/Config/Parser.swift", "Resources/logo.png"])
  }

  @Test func totalFilesDefaultsToTheListedFiles() {
    let diff = BranchDiff(
      sessionId: "s", branch: nil, baseRef: "origin/main", mergeBase: "abc", commits: 0, files: [],
      capturedAt: GoldenFixtureTests.sampleDate
    )
    #expect(diff.totalFiles == 0)
    #expect(!diff.truncated)
  }
}
