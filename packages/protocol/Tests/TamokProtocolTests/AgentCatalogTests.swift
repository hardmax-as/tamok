import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AgentCatalogTests {
  @Test func catalogIncludesAtLeastThirtyDistinctCodingAgents() {
    #expect(AgentCatalog.all.count >= 30)
    let ids = Set(AgentCatalog.all.map(\.id))
    #expect(ids.count == AgentCatalog.all.count)
    #expect(AgentCatalog.all.filter(\.hasRichAdapter).map(\.id) == [
      "claude",
      "codex",
      "opencode",
      "gemini",
      "pi",
      "kimi",
    ])
  }

  @Test func lookupMatchesCanonicalIDsAliasesAndDisplayNames() {
    #expect(AgentCatalog.lookup(program: "aider")?.displayName == "Aider")
    #expect(AgentCatalog.lookup(program: "droid")?.displayName == "Factory Droid")
    #expect(AgentCatalog.lookup(program: "cursor-agent")?.displayName == "Cursor Agent")
    #expect(AgentCatalog.lookup(program: "vibe")?.displayName == "Mistral Vibe")
    #expect(AgentCatalog.lookup(program: "crush")?.displayName == "Charm Crush")
    #expect(AgentCatalog.lookup(program: "cn")?.displayName == "Continue")
    #expect(AgentCatalog.lookup(program: "kiro-cli")?.displayName == "Kiro")
    #expect(AgentCatalog.lookup(program: "kimi-code")?.displayName == "Kimi")
    #expect(AgentCatalog.lookup(program: "unknown-tool") == nil)
  }

  @Test func matchExtendedDetectsDirectBinariesScriptRunnersAndSkipsHelp() {
    #expect(AgentCatalog.matchExtended(command: "/opt/homebrew/bin/aider --model sonnet")?.id == "aider")
    #expect(AgentCatalog.matchExtended(command: "goose session")?.id == "goose")
    #expect(AgentCatalog.matchExtended(command: "node /usr/local/lib/node_modules/cline/bin/cline.js")?.id == "cline")
    #expect(AgentCatalog.matchExtended(command: "python3 /Users/u/.local/bin/aider --dark-mode")?.id == "aider")
    #expect(AgentCatalog.matchExtended(command: "q chat")?.id == "amazon-q")
    #expect(AgentCatalog.matchExtended(command: "q --version") == nil)
    #expect(AgentCatalog.matchExtended(command: "aider --help") == nil)
  }

  @Test func llamaCppProviderHasExpectedMetadata() {
    #expect(LocalModelServer.Provider.llamaCpp.displayName == "llama.cpp")
    #expect(LocalModelServer.Provider.llamaCpp.defaultPort == 8081)
    #expect(LocalModelServer.Provider.llamaCpp.defaultBaseURL == "http://127.0.0.1:8081")
  }
}
