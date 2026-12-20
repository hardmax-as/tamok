import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Gemini (`agy`) emits no OSC status, so its working ring comes from the loopback host's adapter state for the
/// same Rosta session, even when that session's `cwd` is not the tab's folder.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct SidebarGeminiActivityTests {
  @Test func loopbackWorkingStateLightsGeminiForAPlainShellTab() async throws {
    let fixture = try await LoopbackHostFixture(prefix: "gemini-ring")
    let (workspace, host, worktree, evidence) = (fixture.workspace, fixture.host, fixture.worktree, fixture.elsewhere)

    // A plain shell tab (no start agent, so `shell.mark` is nil) in which the user ran `agy`.
    let shell = LocalShell(id: UUID(), folder: worktree.path, agent: nil, backend: .rosta)
    fixture.local.appendSession(shell)
    let owner = UUID()
    defer { LocalLiveAgents.shared.setBackground(nil, for: shell.id, owner: owner) }

    host.store.apply(.snapshot(seq: 7, sessions: [Self.gemini(shell: shell, cwd: evidence.path, state: .idle)]))
    #expect(workspace.workingAgentMarks(in: worktree.path).isEmpty)
    #expect(!workspace.checkoutHasWorkingAgent(worktree.path))

    host.store.apply(.snapshot(seq: 8, sessions: [Self.gemini(shell: shell, cwd: evidence.path, state: .working)]))
    #expect(workspace.resolvedLocalState(for: shell) == .working)
    // Before the foreground probe lands, the hosted session's agent supplies the mark.
    #expect(workspace.workingAgentMarks(in: worktree.path) == [.gemini])
    #expect(workspace.checkoutHasWorkingAgent(worktree.path))

    // The foreground probe recognises `agy` as Gemini; the ring stays Gemini.
    LocalLiveAgents.shared.setBackground(.gemini, for: shell.id, owner: owner)
    #expect(workspace.workingAgentMarks(in: worktree.path) == [.gemini])

    host.store.apply(.snapshot(seq: 9, sessions: [
      Self.gemini(shell: shell, cwd: evidence.path, state: .needsYou(reason: .input)),
    ]))
    #expect(workspace.needsYouAgentMarks(in: worktree.path) == [.gemini])
    #expect(!workspace.checkoutHasWorkingAgent(worktree.path))
    await fixture.cleanUp()
  }

  /// A recognised `agy` tab rings Gemini on the worktree that holds the tab, and only there.
  @Test func geminiRingLandsOnTheTabsWorktreeOnly() async throws {
    let fixture = try await LoopbackHostFixture(prefix: "gemini-worktree")
    let (workspace, other) = (fixture.workspace, fixture.elsewhere)
    let tabFolder = fixture.worktree

    let shell = LocalShell(id: UUID(), folder: tabFolder.path, agent: nil, backend: .rosta)
    fixture.local.appendSession(shell)
    let owner = UUID()
    LocalLiveAgents.shared.setBackground(.gemini, for: shell.id, owner: owner)
    defer { LocalLiveAgents.shared.setBackground(nil, for: shell.id, owner: owner) }

    fixture.host.store.apply(.snapshot(seq: 7, sessions: [
      Self.gemini(shell: shell, cwd: tabFolder.path, state: .working),
    ]))
    #expect(workspace.workingAgentMarks(in: tabFolder.path) == [.gemini])
    #expect(workspace.checkoutHasWorkingAgent(tabFolder.path))
    #expect(workspace.workingAgentMarks(in: other.path).isEmpty)
    #expect(!workspace.checkoutHasWorkingAgent(other.path))
    await fixture.cleanUp()
  }

  @Test func antigravityBinaryNameClassifiesAsGemini() {
    let result = LocalTitleProcess.classify(
      executablePath: "/Applications/Antigravity.app/Contents/MacOS/antigravity", arguments: ["antigravity"]
    )
    #expect(result.agent == .gemini)
  }

  private static func gemini(shell: LocalShell, cwd: String, state: SessionState) -> SessionSummary {
    SessionSummary(
      id: "rosta_" + shell.name, title: "Gemini", agent: "agy", source: "rosta",
      cwd: cwd, state: state, statusSource: .heuristic, updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
  }
}
