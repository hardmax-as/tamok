import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// A keeper session with keyboard input but no composer (TAM-144): the keys sheet, Stop and Paste each send the
/// shell instance on screen, so the host can refuse them when that shell has been replaced.
@Suite(.timeLimit(.minutes(5)))
struct KeeperKeysModelTests {
  @Test func keysStopAndPasteCarryTheShellOnScreen() async {
    let shell = UUID()
    var session = SessionSummary(
      id: "keeper:build", title: "Build", agent: "claude", source: "keeper", cwd: nil, state: .working,
      statusSource: .programStatus, updatedAt: Date(), capabilities: [.readScreen, .sendKeys]
    )
    session.terminalInstance = shell
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(.live)
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: session.id, store: store, client: client)

    await model.sendKey(.up)
    await model.stop()
    await model.paste(["make test"])
    #expect(client.calls == [.key(.up, session.id), .key(.escape, session.id), .paste("make test", session.id)])
    #expect(client.instances == [shell, shell, shell])
  }
}
