import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CodexConversationFixtureTests {
  @Test func selectedReadAndPage() throws {
    let scope = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let thread = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let read = CodexConversationRead(sessionId: "terminal", scope: scope, thread: thread)
    try GoldenFixture.assert(ClientFrame.readCodexConversation(requestId: "r", read: read), file: "read-codex.v1.json")
    let choice = CodexConversationPage.Choice(id: thread, title: "Selected", updatedAt: GoldenFixtureTests.sampleDate)
    let page = CodexConversationPage(
      read: read,
      choices: [choice],
      entries: [.init(id: "a", role: .assistant, text: "OK")]
    )
    try GoldenFixture.assert(ServerFrame.codexConversation(requestId: "r", page: page), file: "codex-page.v1.json")
  }
}
