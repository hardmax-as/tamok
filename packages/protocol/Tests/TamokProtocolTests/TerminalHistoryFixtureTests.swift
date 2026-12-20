import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TerminalHistoryFixtureTests {
  @Test func readAndReply() throws {
    try GoldenFixture.assert(
      ClientFrame.readTerminalHistory(requestId: "r", sessionId: "s"), file: "read-history.v1.json"
    )
    try GoldenFixture.assert(ServerFrame.terminalHistory(
      requestId: "r", sessionId: "s", page: TerminalHistory(text: "early\nlast", columns: 72)
    ), file: "terminal-history.v1.json")
  }
}
