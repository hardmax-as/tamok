import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The Changes tab and commit box against real git in throwaway repositories under /tmp (TAM-23): what the
/// tab reads, the diff, and that commit and push do exactly what the user tapped, and nothing on main or
/// in a conflicted tree without the second confirmation.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct ChangesGitTests {
  let service = ChangesService()

  /// a.txt modified, gone.txt deleted, new.txt untracked, old.txt renamed and staged.
  static func dirty(_ repo: ThrowawayRepo) async throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.remove("gone.txt")
    try repo.write("new.txt", "brand new\n")
    try await repo.git(["mv", "old.txt", "renamed.txt"])
  }

  @Test func readsBranchUpstreamDefaultBranchAndFiles() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try repo.write("a.txt", "one\ntwo\nthree\nahead\n")
    try await repo.git(["commit", "-q", "-am", "ahead of main"])
    try await repo.git(["push", "-q", "--set-upstream", "origin", "feat/x"])
    try repo.write("b.txt", "local\n")
    try await repo.git(["add", "b.txt"])
    try await repo.git(["commit", "-q", "-m", "local only"])
    try await Self.dirty(repo)

    let changes = try await service.changes(for: repo.session())
    #expect(changes.sessionId == "zmx:repo")
    #expect(changes.branch == "feat/x")
    #expect(changes.upstream == BranchComparison(ref: "origin/feat/x", ahead: 1, behind: 0))
    #expect(changes.defaultBranch == BranchComparison(ref: "origin/main", ahead: 2, behind: 0))
    #expect(!changes.isDefaultBranch)
    #expect(!changes.blocksWrites)
    #expect(changes.files.map(\.path) == ["a.txt", "gone.txt", "new.txt", "renamed.txt"])
    #expect(changes.files.map(\.status) == [.modified, .deleted, .untracked, .renamed])
    #expect(changes.totalFiles == 4)
    let edited = try #require(changes.files.first)
    #expect(edited.additions == 2)
    #expect(edited.deletions == 2)
    #expect(changes.files[3].originalPath == "old.txt")
    #expect(changes.pullRequest == nil, "no gh in this service")
  }

  @Test func aSubdirectoryCwdFindsItsWorktreeAndAPlainFolderIsRefused() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try repo.write("src/deep/x.txt", "x\n")
    let changes = try await service.changes(for: repo.session(cwd: repo.root + "/src/deep"))
    #expect(changes.files.map(\.path) == ["src/deep/x.txt"], "paths are relative to the worktree root")

    let plain = repo.base.appendingPathComponent("plain").path
    try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
    await #expect(throws: ChangesService.notAWorktree) { try await service.changes(for: repo.session(cwd: plain)) }
    var noFolder = repo.session()
    noFolder.cwd = nil
    await #expect(throws: ChangesService.notAWorktree) { try await service.changes(for: noFolder) }
  }

  @Test func diffOfATrackedAndAnUntrackedFileAndRefusals() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try await Self.dirty(repo)
    let session = repo.session()

    let tracked = try await service.diff(for: session, path: "a.txt")
    #expect(tracked.lines.filter { $0.kind == .removed }.map(\.text) == ["two"])
    #expect(tracked.lines.filter { $0.kind == .added }.map(\.text) == ["TWO", "four"])
    let untracked = try await service.diff(for: session, path: "new.txt")
    #expect(untracked.lines.filter { $0.kind == .added }.map(\.text) == ["brand new"])
    let renamed = try await service.diff(for: session, path: "renamed.txt")
    #expect(renamed.lines.contains { $0.text.contains("rename from old.txt") })

    await #expect(throws: WireError.self) { try await service.diff(for: session, path: "../outside.txt") }
    await #expect(throws: WireError.self) { try await service.diff(for: session, path: "/etc/hosts") }
    // A clean, tracked file is not listed, so it is not readable through the tab.
    let unlisted = await #expect(throws: WireError.self) { try await service.diff(for: session, path: "README") }
    #expect(unlisted?.code == .unknownSession)
  }

  @Test func anUntrackedSymlinkShowsOnlyItsTarget() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try FileManager.default.createSymbolicLink(atPath: repo.root + "/link", withDestinationPath: "/etc/hosts")
    let diff = try await service.diff(for: repo.session(), path: "link")
    #expect(diff.lines.filter { $0.kind == .added }.map(\.text) == ["/etc/hosts"])
  }

  @Test(.enabled(if: GitHookListSupport.isAvailable))
  func commitTakesExactlyTheTickedFilesAndLeavesTheRest() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try await Self.dirty(repo)
    try repo.write("staged.txt", "staged but not ticked\n")
    try await repo.git(["add", "staged.txt"])

    try await service.commit(
      for: repo.session(), message: "  feat: tick three\n", paths: ["a.txt", "new.txt", "renamed.txt"],
      confirmDefaultBranch: false
    )
    #expect(try await repo.lastCommitFiles() == ["a.txt", "new.txt", "old.txt", "renamed.txt"])
    #expect(try await repo.git(["log", "-1", "--format=%B"]).trimmingCharacters(in: .whitespacesAndNewlines)
      == "feat: tick three")
    let after = try await service.changes(for: repo.session())
    #expect(after.files.map(\.path) == ["gone.txt", "staged.txt"], "unticked changes stay, staged ones stay staged")
    #expect(after.files.last?.staged == true)
  }

  @Test func commitRefusesBadRequestsAndChangesNothing() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try await Self.dirty(repo)
    let before = try await repo.head()
    let session = repo.session()
    struct Case {
      var message: String
      var paths: [String]
      var code: WireErrorCode = .refused
    }
    let cases = [
      Case(message: "   ", paths: ["a.txt"]),
      Case(message: "msg", paths: []),
      Case(message: "msg", paths: ["README"]),
      Case(message: "msg", paths: ["../a.txt"]),
      Case(message: "msg", paths: ["a.txt", "a.txt"]),
      Case(
        message: String(repeating: "m", count: WireLimits.maxCommitMessageCharacters + 1),
        paths: ["a.txt"],
        code: .tooLarge
      ),
    ]
    for item in cases {
      let error = await #expect(throws: WireError.self) {
        try await service.commit(for: session, message: item.message, paths: item.paths, confirmDefaultBranch: false)
      }
      #expect(error?.code == item.code, "\(item.paths)")
    }
    #expect(try await repo.head() == before)
    #expect(try await service.changes(for: session).files.count == 4)
  }

  @Test(.enabled(if: GitHookListSupport.isAvailable))
  func mainNeedsTheSecondConfirmationForCommitAndPush() async throws {
    let repo = try await ThrowawayRepo.make(branch: "main")
    defer { repo.delete() }
    try repo.write("a.txt", "changed on main\n")
    let session = repo.session(branch: "main")
    #expect(try await service.changes(for: session).isDefaultBranch)
    let before = try await repo.head()

    let commit = await #expect(throws: WireError.self) {
      try await service.commit(for: session, message: "m", paths: ["a.txt"], confirmDefaultBranch: false)
    }
    #expect(commit?.code == .needsConfirmation)
    #expect(try await repo.head() == before)
    try await service.commit(for: session, message: "m", paths: ["a.txt"], confirmDefaultBranch: true)
    #expect(try await repo.head() != before)

    let push = await #expect(throws: WireError.self) {
      try await service.push(for: session, confirmDefaultBranch: false)
    }
    #expect(push?.code == .needsConfirmation)
    #expect(try await repo.remoteHead("main") != repo.head())
    try await service.push(for: session, confirmDefaultBranch: true)
    #expect(try await repo.remoteHead("main") == repo.head())
  }

  @Test func conflictsAndAMergeInProgressRefuseCommitAndPush() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try repo.write("a.txt", "feature side\n")
    try await repo.git(["commit", "-q", "-am", "feature"])
    try await repo.git(["switch", "-q", "main"])
    try repo.write("a.txt", "main side\n")
    try await repo.git(["commit", "-q", "-am", "main"])
    try await repo.git(["switch", "-q", "feat/x"])
    _ = try? await repo.git(["merge", "-q", "main"])
    let session = repo.session()

    let changes = try await service.changes(for: session)
    #expect(changes.conflicted)
    #expect(changes.operation == "merge")
    #expect(changes.files.first { $0.path == "a.txt" }?.status == .conflicted)
    let before = try await repo.head()
    for confirm in [false, true] {
      let commit = await #expect(throws: WireError.self) {
        try await service.commit(for: session, message: "m", paths: ["a.txt"], confirmDefaultBranch: confirm)
      }
      #expect(commit?.code == .refused)
      let push = await #expect(throws: WireError.self) {
        try await service.push(for: session, confirmDefaultBranch: confirm)
      }
      #expect(push?.code == .refused)
    }
    #expect(try await repo.head() == before)
  }

  @Test func pushCreatesTheUpstreamThenFastForwardsAndNeverForces() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try repo.write("a.txt", "first\n")
    try await repo.git(["commit", "-q", "-am", "first"])
    let session = repo.session()

    try await service.push(for: session, confirmDefaultBranch: false)
    #expect(try await repo.remoteHead("feat/x") == repo.head())
    #expect(try await service.changes(for: session).upstream == BranchComparison(
      ref: "origin/feat/x",
      ahead: 0,
      behind: 0
    ))

    // Someone else pushes; our rewritten history must not overwrite theirs.
    let theirs = repo.base.appendingPathComponent("theirs").path
    try await repo.git(["clone", "-q", "-b", "feat/x", repo.origin, theirs], in: repo.base.path)
    try await repo.git(
      ["-c", "user.name=O", "-c", "user.email=o@example.com", "commit", "-q", "--allow-empty", "-m", "theirs"],
      in: theirs
    )
    try await repo.git(["push", "-q"], in: theirs)
    let remote = try await repo.remoteHead("feat/x")
    try repo.write("a.txt", "mine\n")
    try await repo.git(["commit", "-q", "-am", "mine"])
    let error = await #expect(throws: WireError.self) {
      try await service.push(for: session, confirmDefaultBranch: false)
    }
    #expect(error?.code == .refused)
    #expect(try await repo.remoteHead("feat/x") == remote, "the remote keeps their commit")
  }

  @Test func readsNeverTakeTheIndexLockAndPathspecsAreLiteral() async throws {
    let runner = FakeCommandRunner { request in
      request.arguments.contains("--show-toplevel") ? .ok("/r/repo\n") : .ok("")
    }
    let service = ChangesService(runner: runner)
    let session = SessionSummary(
      id: "s", title: "t", agent: "claude", source: "zmx", cwd: "/r/repo/src", state: .idle, statusSource: .hook,
      updatedAt: Date()
    )
    _ = try await service.changes(for: session)
    #expect(!runner.requests.isEmpty)
    for request in runner.requests {
      #expect(request.executable == "/usr/bin/git")
      #expect(request.arguments.contains("--no-optional-locks"))
      #expect(request.arguments.contains("core.fsmonitor=false"))
      #expect(request.environment["GIT_LITERAL_PATHSPECS"] == "1")
      #expect(request.environment["GIT_OPTIONAL_LOCKS"] == "0")
      #expect(request.timeout <= .seconds(5))
    }
    let rest = runner.requests.dropFirst()
    #expect(
      rest.allSatisfy { Array($0.arguments.prefix(2)) == ["-C", "/r/repo"] },
      "git runs in the worktree root only"
    )
  }
}
