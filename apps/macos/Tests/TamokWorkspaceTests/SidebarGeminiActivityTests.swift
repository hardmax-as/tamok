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
    let domain = "tamok.test.gemini-ring." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-gemini-" + String(UUID().uuidString.prefix(8)))
    let worktree = root.appending(path: "worktree")
    let evidence = root.appending(path: "evidence")
    try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let local = LocalWorkspace(
      defaults: defaults, home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path],
      zmxCandidates: [], agentDirectories: []
    )
    let machine = FixtureMachine(id: "local-mac", name: "Local Mac")
    let endpoint = try HostEndpoint(userInput: "http://127.0.0.1:7680")
    let workspace = Workspace(
      makeTransport: { _, _ in machine.makeTransport() },
      records: GeminiHostRecordStore(endpoint: endpoint), defaults: defaults, local: local
    )
    await workspace.start(restoring: nil)
    let host = try #require(workspace.hosts.first)
    for _ in 0 ..< 50 where !host.store.connection.isLive {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(host.store.connection.isLive)

    // A plain shell tab (no start agent, so `shell.mark` is nil) in which the user ran `agy`.
    let shell = LocalShell(id: UUID(), folder: worktree.path, agent: nil, backend: .rosta)
    local.appendSession(shell)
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
    await host.setConnected(false)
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

private struct GeminiHostRecordStore: WorkspaceRecordStoring {
  let endpoint: HostEndpoint

  func load() throws -> [SavedWorkspaceHost] {
    let record = HostRecord(
      id: "local-mac", endpoint: endpoint, deviceId: "dev-local",
      token: "token", hostName: "Local Mac", pairedAt: Date()
    )
    return [SavedWorkspaceHost(id: "local-mac", endpoint: endpoint, record: record)]
  }

  func save(_: HostRecord) throws {}
  func delete(id _: String) throws {}
}
