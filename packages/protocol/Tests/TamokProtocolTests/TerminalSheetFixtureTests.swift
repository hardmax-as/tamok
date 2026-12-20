import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TerminalSheetFixtureTests {
  @Test func aSheetTapRequiresItsHostOffer() throws {
    let file = GoldenFixtureTests.fixtures.appending(path: "client-sheet-input.v1.json")
    let frame = try WireCoding.decoder().decode(ClientFrame.self, from: Data(contentsOf: file))
    let revision = try #require(UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"))
    #expect(frame == .sheetInput(
      requestId: "tap-1",
      sessionId: "tmux:work:%0",
      revision: revision,
      input: .key(.enter)
    ))
    let paste = ClientFrame.sheetInput(
      requestId: "tap-2",
      sessionId: "tmux:work:%0",
      revision: revision,
      input: .paste("text")
    )
    #expect(try WireCoding.decoder().decode(ClientFrame.self, from: WireCoding.wireEncoder().encode(paste)) == paste)
  }
}
