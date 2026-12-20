import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The Changes tab's parsers (TAM-23): `git status --porcelain=v2 -z`, `--numstat -z`, unified diffs, the
/// recorded `gh pr view` output, and the path check every client-sent path passes.
@Suite(.timeLimit(.minutes(5)))
struct ChangesParserTests {
  /// Recorded from git 2.54 in a throwaway repo, object ids shortened (docs/versions/2026-11-28-git-changes.md).
  static let status = [
    "# branch.oid 2312c79",
    "# branch.head feat",
    "# branch.upstream origin/feat",
    "# branch.ab +2 -1",
    "1 .M N... 100644 100644 100644 422c2b7 422c2b7 a.txt",
    "1 .D N... 100644 100644 000000 abaddc0 abaddc0 del.txt",
    "1 M. N... 100644 100644 100644 b68fde2 1611241 keep.txt",
    "2 R. N... 100644 100644 100644 587be6b 587be6b R100 new.txt",
    "old.txt",
    "u UU N... 100644 100644 100644 100644 1111111 2222222 3333333 both.txt",
    "? link",
    "? sp ace.txt",
  ].joined(separator: "\0") + "\0"

  @Test func parsesBranchUpstreamAndEveryRecordKind() {
    let parsed = GitStatusParser.parse(Data(Self.status.utf8))
    #expect(parsed.head == "feat")
    #expect(parsed.upstream == "origin/feat")
    #expect(parsed.ahead == 2)
    #expect(parsed.behind == 1)
    #expect(!parsed.unborn)
    #expect(parsed.files.map(\.path) == ["a.txt", "both.txt", "del.txt", "keep.txt", "link", "new.txt", "sp ace.txt"])
    let byPath = Dictionary(uniqueKeysWithValues: parsed.files.map { ($0.path, $0) })
    #expect(byPath["a.txt"]?.status == .modified)
    #expect(byPath["a.txt"]?.staged == false)
    #expect(byPath["keep.txt"]?.staged == true)
    #expect(byPath["del.txt"]?.status == .deleted)
    #expect(byPath["new.txt"]?.status == .renamed)
    #expect(byPath["new.txt"]?.originalPath == "old.txt")
    #expect(byPath["both.txt"]?.status == .conflicted)
    #expect(byPath["sp ace.txt"]?.status == .untracked)
  }

  @Test func detachedAndUnbornHeads() {
    let detached = GitStatusParser.parse(Data("# branch.oid abc\0# branch.head (detached)\0".utf8))
    #expect(detached.head == nil)
    let unborn = GitStatusParser.parse(Data("# branch.oid (initial)\0# branch.head main\0? a\0".utf8))
    #expect(unborn.unborn)
    #expect(unborn.head == "main")
    #expect(unborn.files == [ChangedFile(path: "a", status: .untracked)])
  }

  @Test func capsPathsAndIgnoresGarbage() {
    let long = String(repeating: "x", count: 5000)
    let parsed = GitStatusParser.parse(Data("? \(long)\0nonsense\0! ignored\01 broken\0".utf8))
    #expect(parsed.files.count == 1)
    #expect(parsed.files.first?.path.count == WireLimits.maxPathCharacters)
  }

  @Test func numstatCountsRenamesUnderTheNewPathAndSkipsBinary() {
    let data = Data("2\t1\ta.txt\0-\t-\timage.png\00\t0\t\0old.txt\0new.txt\0".utf8)
    let counts = GitStatusParser.numstat(data)
    #expect(counts["a.txt"]?.0 == 2)
    #expect(counts["a.txt"]?.1 == 1)
    #expect(counts["image.png"] == nil)
    #expect(counts["new.txt"]?.0 == 0)
    #expect(counts["old.txt"] == nil)
  }

  @Test func diffLinesCarryKindsAndLineNumbers() {
    let diff = """
    diff --git a/a.txt b/a.txt
    index 422c2b7..9d0d2c3 100644
    --- a/a.txt
    +++ b/a.txt
    @@ -1,3 +1,4 @@ header
     one
    -two
    +TWO
    +2.5
     three
    \\ No newline at end of file
    """
    let parsed = GitDiffParser.parse(diff)
    #expect(!parsed.truncated)
    #expect(!parsed.binary)
    #expect(parsed.lines.prefix(4).allSatisfy { $0.kind == .meta })
    let body = Array(parsed.lines.dropFirst(4))
    #expect(body.map(\.kind) == [.hunk, .context, .removed, .added, .added, .context, .meta])
    #expect(body[1] == DiffLine(kind: .context, text: "one", oldLine: 1, newLine: 1))
    #expect(body[2] == DiffLine(kind: .removed, text: "two", oldLine: 2))
    #expect(body[3] == DiffLine(kind: .added, text: "TWO", newLine: 2))
    #expect(body[4] == DiffLine(kind: .added, text: "2.5", newLine: 3))
    #expect(body[5] == DiffLine(kind: .context, text: "three", oldLine: 3, newLine: 4))
  }

  @Test func diffIsCappedInLinesAndCharactersAndKnowsBinary() {
    let long = String(repeating: "y", count: 2000)
    let lines = (0 ..< 50).map { _ in "+" + long }.joined(separator: "\n")
    let parsed = GitDiffParser.parse("@@ -0,0 +1,50 @@\n" + lines, maxLines: 10)
    #expect(parsed.truncated)
    #expect(parsed.lines.count == 10)
    #expect(parsed.lines.dropFirst().allSatisfy { $0.text.count == WireLimits.maxDiffLineCharacters })
    #expect(GitDiffParser.parse("diff --git a/x b/x\nBinary files a/x and b/x differ\n").binary)
    #expect(GitDiffParser.hunkStarts("@@ -5 +7,2 @@") == (5, 7))
  }

  /// Recorded with gh 2.102.0 (`gh pr view --json number,title,state,isDraft,url,baseRefName,statusCheckRollup`),
  /// scrubbed to example names. The fixture host serves the same bytes.
  @Test func recordedGhOutputBecomesADetailWithChecksByName() throws {
    let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/real/gh/pr-view.json")
    let data = try Data(contentsOf: url)
    #expect(String(bytes: data, encoding: .utf8) == FixtureGhRunner.recordedPullRequest + "\n")
    let detail = try #require(PullRequestDetailParser.detail(data))
    #expect(detail.number == 30)
    #expect(detail.state == .merged)
    #expect(detail.title == "Refactor auth middleware")
    #expect(detail.baseBranch == "main")
    #expect(detail.checks == .passing)
    #expect(detail.checkRuns == [
      PullRequestCheck(name: "swift", state: .passing),
      PullRequestCheck(name: "Proof", state: .skipped),
    ])
    #expect(detail.url == "https://github.com/example/shop/pull/30")
  }

  @Test func checksSortFailingFirstAndReadStatusContexts() {
    let rollup: [[String: Any]] = [
      ["name": "lint", "conclusion": "SUCCESS", "status": "COMPLETED"],
      ["name": "build", "status": "IN_PROGRESS"],
      ["context": "ci/legacy", "state": "FAILURE"],
      ["name": "", "conclusion": "FAILURE"],
    ]
    let checks = PullRequestDetailParser.checkRuns(rollup)
    #expect(checks == [
      PullRequestCheck(name: "ci/legacy", state: .failing),
      PullRequestCheck(name: "build", state: .pending),
      PullRequestCheck(name: "lint", state: .passing),
    ])
  }

  @Test func onlyRelativePathsInsideTheWorktreePass() {
    for good in ["a.txt", "src/x.swift", "sp ace.txt", "*", "-n", ".hidden/x"] {
      #expect(ChangesPath.isSafe(good), "\(good)")
    }
    let bad = [
      "",
      "/etc/passwd",
      "../x",
      "a/../../b",
      "a//b",
      "a/",
      "x\ny",
      "x\u{0}y",
      "..",
      String(repeating: "a", count: 1025),
    ]
    for bad in bad {
      #expect(!ChangesPath.isSafe(bad), "\(bad)")
    }
  }
}
