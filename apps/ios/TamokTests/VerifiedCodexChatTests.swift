import Foundation
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct VerifiedCodexChatTests {
  @Test func pickerOnlyFollowsTheSelectedRootInTheSameVerifiedTerminal() throws {
    let thread = UUID()
    var row = SessionSummary(
      id: "old", title: "Codex", agent: "codex", source: "zmx", cwd: "/work", state: .idle,
      statusSource: .stateFile, updatedAt: Date(), capabilities: [.readScreen]
    )
    row.terminalInstance = UUID()
    row.codexConversationScope = UUID()
    let picker = try #require(VerifiedCodexChat(row))
    #expect(picker.destination(in: [row.id: row], selected: thread) == nil)
    row.id = "live"
    row.codexConversationScope = nil
    row.agentSessionID = thread.uuidString
    row.capabilities = [.readTranscript, .sendText]
    #expect(picker.destination(in: [row.id: row], selected: nil) == "live")
    #expect(picker.destination(in: [row.id: row], selected: thread) == "live")
    #expect(picker.destination(in: [row.id: row], selected: UUID()) == nil)
    #expect(picker.destination(in: ["a": row, "b": row], selected: thread) == nil)
    row.terminalInstance = UUID()
    #expect(picker.destination(in: [row.id: row], selected: thread) == nil)
  }
}
