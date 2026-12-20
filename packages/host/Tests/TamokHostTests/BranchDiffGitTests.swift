import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// The Changes tab's "Whole PR" view against real git in throwaway repositories under /tmp (TAM-54): the branch
/// against the merge base with its pull request's base, committed changes only, capped, and refused where there
/// is nothing sensible to compare.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct BranchDiffGitTests {
  let service = ChangesService()

  /// A gh that reports a pull request into `base`.
  static func pullRequests(base: String) -> PullRequestDetailCache {
    let json = #"{"number":7,"title":"t","state":"OPEN","isDraft":false,"baseRefName":"\#(base)"}"#
    return PullRequestDetailCache(runner: FakeCommandRunner { _ in .ok(json) }, lookups: .fixtures(), ghPath: "gh")
  }

  @Test func wholePrIsTheBranchAgainstItsMergeBaseAndOnlyWhatIsCommitted() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    let base = try await repo.head()
    try repo.write("a.txt", "one\nTWO\nthree\n")
    try repo.write("b.txt", "new on the branch\n")
    try await repo.git(["add", "-A"])
    try await repo.git(["commit", "-q", "-m", "branch one"])
    try await repo.git(["mv", "old.txt", "renamed.txt"])
    try await repo.git(["commit", "-q", "-m", "branch two"])
    // main moves on after the branch started: its change is not part of the PR.
    try await repo.git(["switch", "-q", "main"])
    try repo.write("main-only.txt", "main\n")
    try await repo.git(["add", "-A"])
    try await repo.git(["commit", "-q", "-m", "main moves on"])
    try await repo.git(["push", "-q", "origin", "main"])
    try await repo.git(["switch", "-q", "feat/x"])
    // Uncommitted work is the other view's business.
    try repo.write("a.txt", "one\nTWO\nthree\nuncommitted\n")
    try repo.write("scratch.txt", "untracked\n")

    let diff = try await service.branchDiff(for: repo.session())
    #expect(diff.sessionId == "zmx:repo")
    #expect(diff.branch == "feat/x")
    #expect(diff.baseRef == "origin/main")
    #expect(base.hasPrefix(diff.mergeBase))
    #expect(diff.mergeBase.count == 12)
    #expect(diff.commits == 2)
    #expect(diff.files.map(\.file.path) == ["a.txt", "b.txt", "renamed.txt"])
    #expect(diff.files.map(\.file.status) == [.modified, .added, .renamed])
    #expect(diff.files[2].file.originalPath == "old.txt")
    #expect(diff.files[0].file.additions == 1)
    #expect(diff.files[0].file.deletions == 1)
    #expect(diff.totalFiles == 3)
    #expect(!diff.truncated)
    let edited = diff.files[0].lines
    #expect(edited.filter { $0.kind == .removed }.map(\.text) == ["two"])
    #expect(edited.filter { $0.kind == .added }.map(\.text) == ["TWO"], "the uncommitted line is not in it")
    #expect(diff.files[1].lines.filter { $0.kind == .added }.map(\.text) == ["new on the branch"])
    #expect(diff.files[2].lines.contains { $0.text.contains("rename from old.txt") })
    #expect(!diff.files.contains { $0.file.path == "main-only.txt" || $0.file.path == "scratch.txt" })
  }

  @Test func thePullRequestsBaseWinsOverTheDefaultBranch() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try await repo.git(["switch", "-q", "-c", "release", "main"])
    try repo.write("a.txt", "release fix\n")
    try await repo.git(["commit", "-q", "-am", "release fix"])
    try await repo.git(["push", "-q", "origin", "release"])
    try await repo.git(["switch", "-q", "-c", "feat/y"])
    try repo.write("y.txt", "y\n")
    try await repo.git(["add", "-A"])
    try await repo.git(["commit", "-q", "-m", "y"])

    let service = ChangesService(pullRequests: Self.pullRequests(base: "release"))
    let diff = try await service.branchDiff(for: repo.session(branch: "feat/y"))
    #expect(diff.baseRef == "origin/release")
    #expect(diff.files.map(\.file.path) == ["y.txt"], "the release fix is in the base, not the PR")
    #expect(diff.commits == 1)

    // Against the default branch the release fix would show too.
    let fallback = try await self.service.branchDiff(for: repo.session(branch: "feat/y"))
    #expect(fallback.baseRef == "origin/main")
    #expect(fallback.files.map(\.file.path) == ["a.txt", "y.txt"])
  }

  @Test func anUnsafeOrMissingBaseFallsBackToTheDefaultBranch() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try repo.write("x.txt", "x\n")
    try await repo.git(["add", "-A"])
    try await repo.git(["commit", "-q", "-m", "x"])
    for base in ["--output=/tmp/tamok-pwned", "../main", "main..HEAD", "no-such-branch", "a b"] {
      let service = ChangesService(pullRequests: Self.pullRequests(base: base))
      let diff = try await service.branchDiff(for: repo.session())
      #expect(diff.baseRef == "origin/main", "\(base)")
      #expect(diff.files.map(\.file.path) == ["x.txt"])
    }
    #expect(!FileManager.default.fileExists(atPath: "/tmp/tamok-pwned"))
  }

  @Test func theDefaultBranchAnEmptyRepoAndAPlainFolderAreRefused() async throws {
    let main = try await ThrowawayRepo.make(branch: "main")
    defer { main.delete() }
    let onMain = await #expect(throws: WireError.self) {
      try await service.branchDiff(for: main.session(branch: "main"))
    }
    #expect(onMain?.code == .refused)

    let lonely = try await ThrowawayRepo.make(withOrigin: false)
    defer { lonely.delete() }
    try await lonely.git(["branch", "-q", "-D", "main"])
    let noBase = await #expect(throws: WireError.self) { try await service.branchDiff(for: lonely.session()) }
    #expect(noBase?.code == .refused, "no default branch to compare with")

    // An orphan branch shares no history with main: `git merge-base` exits 1.
    let orphan = try await ThrowawayRepo.make()
    defer { orphan.delete() }
    try await orphan.git(["switch", "-q", "--orphan", "lonely"])
    try await orphan.git(["commit", "-q", "--allow-empty", "-m", "a world of its own"])
    let unrelated = await #expect(throws: WireError.self) {
      try await service.branchDiff(for: orphan.session(branch: "lonely"))
    }
    #expect(unrelated?.code == .refused)
    #expect(unrelated?.message.contains("no history") == true)

    let plain = main.base.appendingPathComponent("plain").path
    try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
    await #expect(throws: ChangesService.notAWorktree) {
      try await service.branchDiff(for: main.session(cwd: plain))
    }
  }

  @Test func linesAreCappedAcrossFilesAndTheCutIsMarked() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    let long = (0 ..< WireLimits.maxDiffLines + 500).map { "line \($0)" }.joined(separator: "\n") + "\n"
    try repo.write("big.txt", long)
    try repo.write("zz-after.txt", "after the budget\n")
    try await repo.git(["add", "-A"])
    try await repo.git(["commit", "-q", "-m", "big"])

    let diff = try await service.branchDiff(for: repo.session())
    #expect(diff.truncated)
    #expect(diff.lineCount <= WireLimits.maxDiffLines)
    #expect(diff.files.map(\.file.path) == ["big.txt", "zz-after.txt"], "every file is listed")
    #expect(diff.files.last?.lines.isEmpty == true, "the budget ran out before the second file")
    #expect(diff.files.first?.file.additions == WireLimits.maxDiffLines + 500)
  }

  @Test func everyGitCallIsAReadInTheWorktreeRoot() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try repo.write("x.txt", "x\n")
    try await repo.git(["add", "-A"])
    try await repo.git(["commit", "-q", "-m", "x"])
    let runner = RecordingRunner()
    _ = try await ChangesService(runner: runner).branchDiff(for: repo.session())
    let requests = runner.requests
    #expect(requests.count > 3)
    for request in requests.dropFirst() {
      // git names the root with /private in front of /tmp.
      #expect(request.arguments.first == "-C")
      #expect(request.arguments.dropFirst().first?.hasSuffix(repo.root) == true)
      #expect(request.arguments.contains("--no-optional-locks"))
      #expect(request.timeout <= .seconds(5))
      if request.arguments.contains("diff") {
        #expect(request.arguments.contains("--no-ext-diff"))
        #expect(request.arguments.contains("--no-textconv"))
      }
      for write in ["commit", "push", "add", "reset", "checkout", "switch", "fetch"] {
        #expect(!request.arguments.contains(write), "\(request.arguments)")
      }
    }
  }
}

/// `git diff --name-status -z -M` and the split of one patch into its files (TAM-54).
@Suite(.timeLimit(.minutes(5)))
struct BranchDiffParserTests {
  @Test func nameStatusReadsEveryKindAndSkipsGarbage() {
    let raw = "M\0a b.txt\0A\0new.txt\0D\0gone.txt\0R087\0old.txt\0renamed.txt\0C100\0src.txt\0copy.txt\0"
      + "T\0link\0X\0weird\0Q"
    let files = BranchDiffParser.nameStatus(Data(raw.utf8))
    #expect(files.map(\.path) == ["a b.txt", "new.txt", "gone.txt", "renamed.txt", "copy.txt", "link", "weird"])
    #expect(files.map(\.status) == [.modified, .added, .deleted, .renamed, .copied, .typeChanged, .unknown])
    #expect(files[3].originalPath == "old.txt")
    #expect(files[4].originalPath == "src.txt")
  }

  @Test func aPatchSplitsAtEachFileHeaderOnly() {
    let patch = """
    diff --git a/a.txt b/a.txt
    index 1..2 100644
    --- a/a.txt
    +++ b/a.txt
    @@ -1 +1 @@
    -diff --git a/fake b/fake
    +still a.txt
    diff --git a/b.png b/b.png
    Binary files a/b.png and b/b.png differ

    """
    let sections = BranchDiffParser.sections(patch)
    #expect(sections.count == 2)
    #expect(sections[0].hasPrefix("diff --git a/a.txt"))
    #expect(sections[0].contains("+still a.txt"))
    #expect(sections[1].contains("Binary files"))
    #expect(BranchDiffParser.sections("").isEmpty)
  }

  @Test func onlyPlainBranchNamesAreUsedAsABase() {
    for good in ["main", "release/2.4", "feat/x-y_z.1"] {
      #expect(BranchDiffParser.isPlainBranchName(good), "\(good)")
    }
    for bad in [
      "",
      "-x",
      "--output=/tmp/x",
      "a..b",
      "a b",
      "a~1",
      "a^",
      "a:b",
      "/main",
      "main/",
      "x.lock",
      "a\nb",
      "a*",
      "a?",
      "a[",
      "a\\b",
      "@{u}",
      String(repeating: "a", count: 256),
    ] {
      #expect(!BranchDiffParser.isPlainBranchName(bad), "\(bad)")
    }
  }
}

/// Runs commands for real and remembers them.
private final class RecordingRunner: CommandRunner {
  private let log = Mutex<[CommandRequest]>([])

  func run(_ request: CommandRequest) async throws -> CommandResult {
    log.withLock { $0.append(request) }
    return try await ProcessCommandRunner().run(request)
  }

  var requests: [CommandRequest] {
    log.withLock { $0 }
  }
}
