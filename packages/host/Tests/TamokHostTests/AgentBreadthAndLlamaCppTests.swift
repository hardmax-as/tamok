import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AgentBreadthAndLlamaCppTests {
  @Test func processFinderDetectsExtendedCodingAgentsAcrossShellTrees() {
    let table = ProcessTable(psOutput: """
    100 1 /bin/zsh
    101 100 /opt/homebrew/bin/aider --model ollama_chat/qwen2.5-coder
    200 1 /bin/zsh
    201 200 /usr/local/bin/droid
    300 1 /bin/zsh
    301 300 node /usr/local/bin/cline.js
    """)
    let aider = AgentProcessFinder.find(root: 100, in: table)
    #expect(aider.agent == nil)
    #expect(aider.catalogAgent == "aider")
    #expect(aider.resolvedAgentName == "aider")

    let droid = AgentProcessFinder.find(root: 200, in: table)
    #expect(droid.catalogAgent == "droid")

    let cline = AgentProcessFinder.find(root: 300, in: table)
    #expect(cline.catalogAgent == "cline")
  }

  @Test func terminalSummaryAndKeeperIdentityPreserveCatalogAgentID() async {
    let summary = await TerminalSummary(
      id: "pane-1",
      source: "tmux",
      agent: nil,
      detectedAgent: "goose",
      enrichment: nil,
      cwd: nil,
      paneTitle: "Refactor",
      placeholder: "work:0.0"
    ).make(worktrees: WorktreeResolver(runner: ProcessCommandRunner()))
    #expect(summary.agent == "goose")

    let keeperRow = SessionSummary(
      id: "k1", title: "Shell", agent: "shell", source: "keeper", cwd: nil,
      state: .idle, statusSource: .programStatus, updatedAt: .now
    ).withIdentity(KeeperIdentity.Found(catalogAgent: "cursor-agent"))
    #expect(keeperRow.agent == "cursor-agent")
  }

  @Test func localModelSourceProbesLlamaCppServer() async throws {
    let source = LocalModelSource(read: { endpoint in
      guard endpoint == .llamaCpp else { throw URLError(.cannotConnectToHost) }
      return Data(#"{"object":"list","data":[{"id":"/models/qwen2.5-coder-32b-q4_k_m.gguf"}]}"#.utf8)
    })
    let servers = await source.sample()
    let llama = try #require(servers.first { $0.provider == .llamaCpp })
    #expect(llama.models == [.init("qwen2.5-coder-32b-q4_k_m.gguf", state: .loaded)])
  }
}
