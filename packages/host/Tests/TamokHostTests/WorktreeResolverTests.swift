import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WorktreeResolverTests {
  @Test func mainRepoRule() {
    // Linked worktree (Claude subagent): common dir is <main>/.git.
    #expect(WorktreeResolver.mainRepo(gitOutput: "/r/app/.claude/worktrees/agent-1\n/r/app/.git\n") == "/r/app")
    // SupaCode worktree under ~/.supacode/repos/<repo>/<slug>.
    let supacode = "/Users/x/.supacode/repos/app/fix-login\n/Users/x/development/app/.git\n"
    #expect(WorktreeResolver.mainRepo(gitOutput: supacode) == "/Users/x/development/app")
    // Main checkout and submodule keep their own toplevel.
    #expect(WorktreeResolver.mainRepo(gitOutput: "/r/app\n/r/app/.git\n") == "/r/app")
    #expect(WorktreeResolver.mainRepo(gitOutput: "/r/app/vendor/lib\n/r/app/.git/modules/lib\n") == "/r/app/vendor/lib")
    #expect(WorktreeResolver.mainRepo(gitOutput: "") == nil)
    #expect(WorktreeResolver.strippedWorktree("/r/app/.claude/worktrees/agent-9") == "/r/app")
    #expect(WorktreeResolver.strippedWorktree("/r/app") == nil)
  }

  @Test func cachesRootsAndBranches() async {
    let runner = FakeCommandRunner { request in
      if request.arguments.contains("--show-toplevel") {
        return .ok("/r/app/.claude/worktrees/agent-1\n/r/app/.git\n")
      }
      return .ok("feature/x\n")
    }
    let resolver = WorktreeResolver(runner: runner)
    let first = await resolver.resolve(cwd: "/r/app/.claude/worktrees/agent-1")
    let second = await resolver.resolve(cwd: "/r/app/.claude/worktrees/agent-1")
    #expect(first == WorktreeResolver.Resolution(repoRoot: "/r/app", branch: "feature/x"))
    #expect(second == first)
    #expect(runner.requests.count == 2)
    let request = runner.requests[0]
    #expect(request.arguments.prefix(2) == ["-C", "/r/app/.claude/worktrees/agent-1"])
    #expect(request.environment["GIT_OPTIONAL_LOCKS"] == "0")
  }

  @Test func failuresAreNotCachedAndDetachedHeadHasNoBranch() async {
    let runner = FakeCommandRunner { request in
      request.arguments.contains("--show-toplevel") ? CommandResult(status: 128, stdout: Data()) : .ok("HEAD\n")
    }
    let resolver = WorktreeResolver(runner: runner)
    #expect(await resolver.resolve(cwd: "/tmp/not-a-repo") == WorktreeResolver.Resolution())
    #expect(await resolver.resolve(cwd: "/tmp/not-a-repo") == WorktreeResolver.Resolution())
    #expect(runner.requests.count == 2)
    #expect(await resolver.branch(cwd: "/r/detached") == nil)
    #expect(await resolver.resolve(cwd: "relative/path") == WorktreeResolver.Resolution())
  }
}
