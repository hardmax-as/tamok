import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct GeminiSessionModelTests {
  @Test func liveInteractiveGeminiSessionOpensWritableComposerAndSendsOnce() async {
    let conversationID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    var session = SessionSummary(
      id: "zmx:supa-gemini~11111111-2222-4333-8444-555555555555~\(conversationID)",
      title: "Fix parser timeout",
      agent: "gemini",
      agentSessionID: conversationID,
      source: "zmx",
      cwd: "/Users/example/dev/app",
      state: .idle,
      statusSource: .stateFile,
      updatedAt: Date(),
      repoRoot: "/Users/example/dev/app",
      branch: "fix/parser-timeout",
      preview: "Updated the parser timeout.",
      capabilities: [.readScreen, .readTranscript, .sendText, .sendKeys, .readTerminalHistory]
    )
    .withModel(SessionModel(name: "gemini-4-neon", effort: "xhigh", observedAt: Date()))
    session.terminalInstance = UUID()

    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(.live)
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: session.id, store: store, client: client)

    #expect(model.canCompose)
    #expect(model.showsQuickKeys)
    #expect(model.composerPlaceholder == "Reply to Gemini…")
    #expect(VerifiedCodexChat(session) == nil)
    #expect(AgentStyle.name(for: "gemini") == "Gemini")
    #expect(AgentStyle.symbol(for: "gemini") == "sparkles")
    #expect(InboxSurfaceLabels.session(session) == "Gemini · app")

    model.draft = "Check edge cases too"
    #expect(model.canSend)
    await model.send()
    #expect(client.calls == [.text("Check edge cases too", session.id)])
    #expect(model.draft.isEmpty)
  }
}
