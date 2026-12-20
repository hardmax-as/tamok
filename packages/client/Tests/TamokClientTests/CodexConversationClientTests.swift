import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CodexConversationClientTests {
  @Test(arguments: [false, true])
  func selectedReadRequiresMatchingScopeAndThread(wrongThread: Bool) async throws {
    let read = CodexConversationRead(sessionId: "terminal", scope: UUID(), thread: UUID())
    var row = Fixtures.session(read.sessionId, .idle)
    row.codexConversationScope = read.scope
    let session = row
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: return [.snapshot(seq: 1, sessions: [session])]
        case let .ping(nonce): return [.pong(nonce: nonce)]
        case let .readCodexConversation(id, request):
          var returned = request
          if wrongThread {
            returned.thread = UUID()
          }
          let entry = TranscriptEntry(id: "a", role: .assistant, text: "Selected reply")
          let page = CodexConversationPage(read: returned, choices: [], entries: [entry])
          return [.codexConversation(requestId: id, page: page), .writeResult(requestId: id, error: nil)]
        default: return []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "test", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    #expect(await eventually { store.sessions[session.id] != nil })
    let client: any HostClient = ConnectionHostClient(connection: connection)
    if wrongThread {
      await #expect(throws: ConnectionError.self) { try await client.readCodexConversation(read) }
    } else {
      #expect(try await client.readCodexConversation(read).entries.first?.text == "Selected reply")
    }
    var expired = read
    expired.scope = UUID()
    let stale = expired
    await #expect(throws: ConnectionError.self) { try await client.readCodexConversation(stale) }
    #expect(store.transcripts.isEmpty)
    await connection.stop()
  }
}
