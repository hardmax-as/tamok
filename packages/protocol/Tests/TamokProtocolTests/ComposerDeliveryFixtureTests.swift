import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ComposerDeliveryFixtureTests {
  @Test func guardedSendAndReadOnlyReceiptHaveDistinctWireForms() throws {
    let revision = try #require(UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"))
    let cases: [(String, ClientFrame)] = [
      ("client-send-to-prompt.v1.json", .sendToPrompt(
        requestId: "send-1", sessionId: "fixture:docs", revision: revision, text: "Continue"
      )),
      ("client-send-text-recipient.v1.json", .sendText(
        requestId: "send-1", sessionId: "fixture:docs", text: "Continue",
        recipient: TextRecipient(
          agent: "claude", agentSessionID: "11111111-1111-4111-8111-111111111111", terminalInstance: revision
        )
      )),
      ("client-read-send-receipt.v1.json", .readSendReceipt(requestId: "check-1", originalId: "send-1")),
    ]
    for (file, expected) in cases {
      let bytes = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: file))
      #expect(try WireCoding.decoder().decode(ClientFrame.self, from: bytes) == expected)
      #expect(try JSONSerialization.jsonObject(with: WireCoding.wireEncoder().encode(expected)) as? NSDictionary ==
        JSONSerialization.jsonObject(with: bytes) as? NSDictionary)
    }
  }

  /// A host from before `recipient` reads the frame as an ordinary message, so the field needs no protocol version.
  @Test func anOlderHostReadsAMessageWithARecipient() throws {
    enum OlderFrame: Codable, Equatable {
      case sendText(requestId: String, sessionId: String, text: String)
    }
    let bytes = try Data(
      contentsOf: GoldenFixtureTests.fixtures.appending(path: "client-send-text-recipient.v1.json")
    )
    #expect(try WireCoding.decoder().decode(OlderFrame.self, from: bytes)
      == .sendText(requestId: "send-1", sessionId: "fixture:docs", text: "Continue"))
  }

  @Test func onlyAnotherAgentConversationOrShellReplacesTheRecipient() {
    let shell = UUID()
    var row = SessionSummary(
      id: "s", title: "Docs", agent: "claude", source: "zmx", cwd: nil, state: .idle, statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: 0), capabilities: [.sendText]
    )
    row.agentSessionID = "one"
    row.terminalInstance = shell
    let recipient = TextRecipient(row)
    var same = row
    same.title = "Another title"
    same.state = .working
    same.updatedAt = Date(timeIntervalSince1970: 9000)
    same.broadcastRevision = UUID()
    #expect(!recipient.isReplaced(in: same))
    same.agentSessionID = nil
    same.terminalInstance = nil
    #expect(!recipient.isReplaced(in: same), "an identity the host lost for a moment proves nothing")
    var other = row
    other.agentSessionID = "two"
    #expect(recipient.isReplaced(in: other))
    other = row
    other.terminalInstance = UUID()
    #expect(recipient.isReplaced(in: other))
    other = row
    other.agent = "shell"
    #expect(recipient.isReplaced(in: other))
  }
}
