import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// A Claude session whose main agent ended its turn while subagents still run keeps its working ring until the
/// host reports the last subagent stopped (`SessionSummary.activeSubagentCount`).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct SidebarSubagentActivityTests {
  @Test func ringStaysOnWhileSubagentsRunAfterTheMainStop() async throws {
    let fixture = try await LoopbackHostFixture(prefix: "subagent-ring")
    let (workspace, host, worktree, elsewhere) = (fixture.workspace, fixture.host, fixture.worktree, fixture.elsewhere)

    let shell = LocalShell(id: UUID(), folder: worktree.path, agent: .claude, backend: .rosta)
    fixture.local.appendSession(shell)
    func claude(_ state: SessionState, subagents: Int) -> SessionSummary {
      var session = SessionSummary(
        id: "rosta_" + shell.name, title: "Claude", agent: "claude", source: "rosta",
        cwd: elsewhere.path, state: state, statusSource: .hook, updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
      )
      session.setActiveSubagents(subagents)
      return session
    }

    host.store.apply(.snapshot(seq: 1, sessions: [claude(.working, subagents: 1)]))
    #expect(workspace.workingAgentMarks(in: worktree.path) == [.claude])

    // The main agent's Stop: idle, but a background subagent is still at work.
    host.store.apply(.snapshot(seq: 2, sessions: [claude(.idle, subagents: 1)]))
    #expect(workspace.workingAgentMarks(in: worktree.path) == [.claude])
    #expect(workspace.checkoutHasWorkingAgent(worktree.path))
    // The tab itself still reports the main agent's state.
    #expect(workspace.resolvedLocalState(for: shell) == .idle)

    // A prompt that needs the user wins over the ring.
    host.store.apply(.snapshot(seq: 3, sessions: [claude(.needsYou(reason: .permission), subagents: 1)]))
    #expect(workspace.workingAgentMarks(in: worktree.path).isEmpty)
    #expect(workspace.needsYouAgentMarks(in: worktree.path) == [.claude])

    // The last subagent stopped.
    host.store.apply(.snapshot(seq: 4, sessions: [claude(.idle, subagents: 0)]))
    #expect(workspace.workingAgentMarks(in: worktree.path).isEmpty)
    #expect(!workspace.checkoutHasWorkingAgent(worktree.path))
    await fixture.cleanUp()
  }

  @Test func hostOnlySessionInTheWorktreeAlsoKeepsItsRing() async throws {
    let fixture = try await LoopbackHostFixture(prefix: "subagent-host")
    var session = SessionSummary(
      id: "zmx:review", title: "Claude", agent: "claude", source: "zmx", cwd: fixture.worktree.path,
      state: .done, statusSource: .hook, updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    session.setActiveSubagents(2)
    fixture.host.store.apply(.snapshot(seq: 1, sessions: [session]))
    #expect(fixture.workspace.workingAgentMarks(in: fixture.worktree.path) == [.claude])
    #expect(fixture.workspace.checkoutHasWorkingAgent(fixture.worktree.path))
    #expect(fixture.workspace.workingAgentMarks(in: fixture.elsewhere.path).isEmpty)
    await fixture.cleanUp()
  }

  /// Claude Code's turn ended but its background shells still run: the host reports the agent idle, so it takes input
  /// and model switches, and `backgroundWork` keeps the sidebar ring on.
  @Test func backgroundShellsKeepTheRingWhileTheAgentIsIdle() async throws {
    let fixture = try await LoopbackHostFixture(prefix: "shell-ring")
    var session = SessionSummary(
      id: "keeper:r-0000000001", title: "Claude", agent: "claude", source: "keeper", cwd: fixture.worktree.path,
      state: .idle, statusSource: .stateFile, updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    session.backgroundWork = true
    fixture.host.store.apply(.snapshot(seq: 1, sessions: [session]))
    #expect(fixture.workspace.workingAgentMarks(in: fixture.worktree.path) == [.claude])
    session.backgroundWork = nil
    fixture.host.store.apply(.snapshot(seq: 2, sessions: [session]))
    #expect(fixture.workspace.workingAgentMarks(in: fixture.worktree.path).isEmpty)
    await fixture.cleanUp()
  }
}
