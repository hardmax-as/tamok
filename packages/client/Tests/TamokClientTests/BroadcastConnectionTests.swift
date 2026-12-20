import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct BroadcastConnectionTests {
  @Test func disconnectAndResetClearSizeEpochAndBroadcastTransport() {
    let store = HostStore()
    func connect() {
      let transport = UUID()
      let sizeEpoch = UUID()
      store.setConnection(.live, liveID: transport)
      store.apply(.sizeEpoch(sizeEpoch))
      #expect(store.liveID == transport)
      #expect(store.sizeEpoch == sizeEpoch)
    }

    connect()
    store.setConnection(.connecting)
    #expect(store.liveID == nil)
    #expect(store.sizeEpoch == nil)

    connect()
    store.reset()
    #expect(store.liveID == nil)
    #expect(store.sizeEpoch == nil)
  }

  @Test func reconnectInvalidatesReviewedTransportAndNeverResends() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: []) }
    let store = HostStore()
    let connection = HostConnectionTests().makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.liveID != nil })
    let original = try #require(store.liveID)
    let revision = UUID()
    let first = try #require(factory.all.first)
    let pending = Task {
      try await connection.broadcast("Status?", sessionId: "s", revision: revision, liveID: original)
    }
    #expect(await eventually { await first.sent.contains {
      if case .broadcastText = $0 {
        true
      } else {
        false
      }
    } })
    await first.fail(.transport("disconnected"))
    await #expect(throws: ConnectionError.transport("disconnected")) { try await pending.value }
    #expect(await eventually { store.liveID != nil && store.liveID != original })
    await #expect(throws: ConnectionError.notConnected) {
      try await connection.broadcast("Status?", sessionId: "s", revision: revision, liveID: original)
    }
    await #expect(throws: ConnectionError.notConnected) {
      try await connection.sheetInput(.key(.enter), sessionId: "s", revision: UUID(), liveID: original)
    }
    await #expect(throws: ConnectionError.notConnected) {
      try await connection.sheetInput(.paste("old"), sessionId: "s", revision: UUID(), liveID: original)
    }
    let second = try #require(factory.all.last)
    #expect(await !(second.sent).contains {
      switch $0 {
      case .broadcastText, .sheetInput, .paste, .sendKey: true
      default: false
      }
    })
    await connection.stop()
  }
}
