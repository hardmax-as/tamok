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
      ("client-read-send-receipt.v1.json", .readSendReceipt(requestId: "check-1", originalId: "send-1")),
    ]
    for (file, expected) in cases {
      let bytes = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: file))
      #expect(try WireCoding.decoder().decode(ClientFrame.self, from: bytes) == expected)
      #expect(try JSONSerialization.jsonObject(with: WireCoding.wireEncoder().encode(expected)) as? NSDictionary ==
        JSONSerialization.jsonObject(with: bytes) as? NSDictionary)
    }
  }
}
