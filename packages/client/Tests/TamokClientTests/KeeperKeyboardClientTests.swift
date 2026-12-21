import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Keys, Stop and Paste carry the shell instance the user saw when tapping (TAM-144), through the client API the app
/// uses.
@Suite(.timeLimit(.minutes(5)))
struct KeeperKeyboardClientTests {
  @Test func theThreeWritesCarryTheShellInstance() async throws {
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [Fixtures.session("a", .working)])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .sendKey(id, _, _, _), let .interruptAndSend(id, _, _, _, _), let .paste(id, _, _, _):
          [.writeResult(requestId: id, error: nil)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "d", configuration: Fixtures.fast) { factory.make() }
    let client: any HostClient = ConnectionHostClient(connection: connection)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let shell = UUID()
    try await client.sendKey(.escape, sessionId: "a", terminalInstance: shell)
    try await client.interruptAndSend("stop", sessionId: "a", terminalInstance: shell)
    try await client.paste("make", sessionId: "a", terminalInstance: shell)
    let transport = try #require(factory.all.first)
    let instances = await transport.sent.compactMap { frame -> UUID?? in
      switch frame {
      case let .sendKey(_, _, _, instance), let .interruptAndSend(_, _, _, instance, _), let .paste(_, _, _, instance):
        .some(instance)
      default: nil
      }
    }
    #expect(instances == [shell, shell, shell])
    await connection.stop()
  }
}
