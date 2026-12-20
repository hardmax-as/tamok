import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct StartWorktreeTests {
  @Test func anAdapterCannotReturnMainOrAnExistingCheckoutAsANewWorktree() throws {
    let repo = RepoEntry(id: "/repo", name: "Repo", kind: .git, worktrees: [
      WorktreeEntry(path: "/trees/existing", branch: "existing", isMain: false),
    ])
    for path in ["/repo", "/repo/../repo", "/trees/existing", "relative", "/bad\0path"] {
      #expect(throws: WireError.self) { try StartWorktrees.checkDestination(path, repo: repo) }
    }
    try StartWorktrees.checkDestination("/trees/new", repo: repo)
    try StartWorktrees.checkDestination("/private/tmp/tamok-new-worktree", repo: repo)
  }

  @Test func createsOnlyANewBranchAndLeavesMainUntouched() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appending(path: "repo").path
    let runner = ProcessCommandRunner()
    let initResult = try await runner.run(CommandRequest("/usr/bin/git", ["init", "-b", "main", root]))
    #expect(initResult.status == 0)
    let commit = try await runner.run(CommandRequest("/usr/bin/git", [
      "-C", root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "core.hooksPath=/dev/null",
      "-c", "commit.gpgSign=false",
      "commit", "--allow-empty", "-m", "initial",
    ]))
    #expect(commit.status == 0)
    let before = try await runner.run(CommandRequest("/usr/bin/git", ["-C", root, "rev-parse", "HEAD"]))
    let repo = RepoEntry(id: root, name: "repo", kind: .git)
    let creator = StartWorktrees(runner: runner)
    let path = try await creator.create(repo: repo, branch: "feat/from-phone")
    let branch = try await runner.run(CommandRequest("/usr/bin/git", ["-C", path, "branch", "--show-current"]))
    #expect(branch.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "feat/from-phone")
    let after = try await runner.run(CommandRequest("/usr/bin/git", ["-C", root, "rev-parse", "HEAD"]))
    #expect(before.stdout == after.stdout)
    for name in ["main", "master", "feat/from-phone", "../escape", "--force", "a;touch-pwn"] {
      await #expect(throws: WireError.self) { try await creator.create(repo: repo, branch: name) }
    }
  }
}
