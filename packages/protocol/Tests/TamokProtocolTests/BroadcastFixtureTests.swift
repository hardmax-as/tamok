import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct BroadcastFixtureTests {
  @Test(arguments: ["a", "  Y  ", "Ｎ", " Yes! ", "nO", "00", " +123 ", "０１", "12.5", "OK", "deny", "Approve", "❌"])
  func refusesDialogAnswers(_ text: String) {
    #expect(BroadcastMessage.looksLikeDialogAnswer(text))
    #expect(!BroadcastMessage.isValid(text))
  }

  @Test func dedicatedRequestPreservesTheReviewedText() throws {
    let file = GoldenFixtureTests.fixtures.appending(path: "client-broadcast.v1.json")
    let frame = try WireCoding.decoder().decode(ClientFrame.self, from: Data(contentsOf: file))
    let revision = try #require(UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"))
    #expect(frame == .broadcastText(
      requestId: "review-1",
      sessionId: "fixture:docs",
      revision: revision,
      text: "  Continue\nStatus?  "
    ))
    #expect(try WireCoding.decoder().decode(ClientFrame.self, from: WireCoding.wireEncoder().encode(frame)) == frame)
    #expect(BroadcastMessage.isValid("  Continue\nStatus?  "))
    #expect(!BroadcastMessage.isValid(" ! run"))
    #expect(!BroadcastMessage.isValid("/exit"))
    #expect(!BroadcastMessage.isValid(" "))
    #expect(!BroadcastMessage.isValid("\u{1b}[201~"))
  }
}
