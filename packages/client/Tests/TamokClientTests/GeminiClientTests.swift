import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct GeminiClientTests {
  @Test func hostStoreDecodesGeminiGoldenSessionWithWritableCapabilitiesAndIdentity() throws {
    let url = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "protocol/Fixtures/server-gemini-session.v1.json")
    let frames = try WireCoding.decoder().decode([ServerFrame].self, from: Data(contentsOf: url))
    let store = HostStore()
    for frame in frames {
      store.apply(frame)
    }
    let session = try #require(store.sessions.values.first)
    #expect(session.agent == "gemini")
    #expect(session.codexConversationScope == nil)
    #expect(session.capabilities.contains([.readScreen, .readTranscript, .sendText, .sendKeys]))
    #expect(session.model?.name == "gemini-4-neon")
    #expect(session.model?.effort == "xhigh")

    let identity = AgentIdentity(session: session)
    #expect(identity.name == "Gemini")
    #expect(identity.mark == .gemini)
    #expect(identity.label == "Gemini · gemini-4-neon")

    let entries = store.transcripts[session.id] ?? []
    #expect(entries.map(\.role) == [.user, .tool, .assistant])
    #expect(entries[1].toolName == "run_command")
    #expect(entries[1].toolResult?.failed == false)
  }

  @Test func liveScreenTailExtractsGeminiBrailleSpinnerAndCutsAtPromptRule() {
    let screen = """
    ● Explored 2 files
    ⣻  Running command...
    └ Tip: Use /cs to search in your codebase.
    ────────────────────────────────────────
    > Auto mode (shift+tab to cycle)
    ────────────────────────────────────────
    esc to cancel      auto · Gemini 4 Neon · xhigh
    """
    let tail = LiveScreenTail(vt: screen)
    #expect(tail.activity == "Running command...")
    #expect(tail.lines == ["● Explored 2 files"])
  }
}
