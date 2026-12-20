import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SizeControlTests {
  @Test func reconnectRestoresTheReaderAndRejectsItsOldGrant() async throws {
    let original = UUID()
    let replacement = UUID()
    let factory = FakeHostFactory { index in
      (nil, { frame in
        switch frame {
        case .hello: [.sizeEpoch(index == 0 ? original : replacement)]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .sizeControl(id, _, _, _): [.writeResult(requestId: id, error: nil)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(
      store: store,
      deviceId: "mac",
      wantsSizeControl: true,
      configuration: Fixtures.fast
    ) {
      factory.make()
    }
    await connection.start()
    await connection.subscribe(sessionId: "shell")
    try #require(await eventually { store.sizeEpoch == original })
    let owner = await connection.nextSizeOwner(epoch: original, pane: UUID())
    try await connection.sizeControl(.take, owner: owner, sessionId: "shell")
    await factory.all[0].fail(.closed)
    try #require(await eventually { store.sizeEpoch == replacement })
    await #expect(throws: ConnectionError.self) {
      try await connection.sizeControl(.resize(columns: 80, rows: 24), owner: owner, sessionId: "shell")
    }
    let sent = await factory.all[1].sent
    #expect(sent.contains(.subscribe(sessionId: "shell", transcript: true, screen: true)))
    #expect(!sent.contains {
      if case .sizeControl = $0 {
        true
      } else {
        false
      }
    })
    await connection.stop()
  }

  @Test func phoneSubscriptionConsumesGeometryWithoutSendingSizeActions() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: []) }
    let store = HostStore()
    let phone = HostConnection(store: store, deviceId: "phone", configuration: Fixtures.fast) { factory.make() }
    await phone.start()
    await phone.subscribe(sessionId: "shell")
    try #require(await eventually { store.connection.isLive })
    let transport = try #require(factory.all.first)
    for cols in [120, 91, 83] {
      await transport.deliver(.screen(ScreenSnapshot(
        sessionId: "shell",
        columns: cols,
        rows: 24,
        vt: "",
        capturedAt: Date()
      )))
      try #require(await eventually { store.screens["shell"]?.columns == cols })
    }
    #expect(store.sizeEpoch == nil)
    #expect(await transport.sent.allSatisfy {
      switch $0 {
      case let .hello(hello): hello.wantsSizeControl == nil
      case .subscribe, .ping: true
      default: false
      }
    })
    await phone.stop()
  }
}
