import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Composer requests keep their IDs and preserve transport uncertainty.
@Suite(.timeLimit(.minutes(5)))
struct RequestIDClientTests {
  func connect() async throws -> (HostConnection, FakeHostFactory) {
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [Fixtures.session("a", .working)])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .sendText(id, _, _, _), let .interruptAndSend(id, _, _, _, _), let .submitLiveDraft(id, _, _, _, _, _):
          [.writeResult(requestId: id, error: nil)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "d", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    return (connection, factory)
  }

  @Test func theThreeSendsCarryTheCallersRequestID() async throws {
    let (connection, factory) = try await connect()
    let client: any HostClient = ConnectionHostClient(connection: connection)
    let draft = LiveDraft(id: UUID(), instance: UUID(), seq: 1, text: "Hi")
    try await client.sendText("once", sessionId: "a", request: ComposerRequest(id: "message-1"))
    try await client.sendText("once", sessionId: "a", request: ComposerRequest(id: "message-1"))
    try await client.interruptAndSend(
      "stop",
      sessionId: "a",
      terminalInstance: nil,
      request: ComposerRequest(id: "message-2")
    )
    try await client.submitLiveDraft(
      draft,
      typed: true,
      interrupt: false,
      sessionId: "a",
      request: ComposerRequest(id: "message-3")
    )
    let transport = try #require(factory.all.first)
    let ids = await transport.sent.compactMap { frame -> String? in
      switch frame {
      case let .sendText(id, _, _, _), let .interruptAndSend(id, _, _, _, _),
           let .submitLiveDraft(id, _, _, _, _, _): id
      default: nil
      }
    }
    #expect(ids == ["message-1", "message-1", "message-2", "message-3"])
    await connection.stop()
  }

  @Test func midSendTransportFailureRemainsUnknown() async throws {
    let (connection, factory) = try await connect()
    let client: any HostClient = ConnectionHostClient(connection: connection)
    let transport = try #require(factory.all.first)
    await transport.refuseSends()
    await #expect(throws: ConnectionError.transport("socket gone")) {
      try await client.sendText("never left", sessionId: "a", request: ComposerRequest(id: "message-1"))
    }
    #expect(ConnectionError.transport("socket gone").mayHaveWrittenToSession)
    await connection.stop()
  }
}
