import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HostConnectionTests {
  func makeConnection(_ factory: FakeHostFactory, store: HostStore) -> HostConnection {
    HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) { factory.make() }
  }

  func hellos(_ transport: FakeTransport) async -> [Hello] {
    await transport.sent.compactMap { frame in
      if case let .hello(hello) = frame {
        return hello
      }
      return nil
    }
  }

  @Test func firstConnectSendsHelloWithoutLastSeqAndGoesLive() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 5, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live && store.lastSeq == 5 })
    let first = try #require(factory.all.first)
    #expect(await hellos(first) == [expectedHello(lastSeq: nil)])
    await connection.stop()
  }

  @Test func reconnectResumesWithLastSeq() async {
    let factory = FakeHostFactory { index, _ in
      index == 0 ? .snapshot(seq: 5, sessions: [Fixtures.session("a", .working)]) : nil
    }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.lastSeq == 5 })
    await factory.all[0].fail(.transport("network lost"))
    #expect(await eventually { factory.all.count == 2 })
    #expect(await eventually { store.connection == .live })
    #expect(await hellos(factory.all[1]) == [expectedHello(lastSeq: 5)])
    #expect(store.sessions["a"]?.state == .working)
    await connection.stop()
  }

  @Test func duplicateFramesAfterReplayAreIgnored() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 5, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let transport = try #require(factory.all.first)
    await transport.deliver(.sessionUpdated(seq: 6, session: Fixtures.session("a", .done)))
    await transport.deliver(.sessionUpdated(seq: 6, session: Fixtures.session("a", .failed)))
    await transport.deliver(.sessionUpdated(seq: 4, session: Fixtures.session("a", .idle)))
    await transport.deliver(.pong(nonce: 99))
    #expect(await eventually { store.lastSeq == 6 })
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.sessions["a"]?.state == .done)
    await connection.stop()
  }

  @Test func writeResultIsMatchedByRequestId() async throws {
    // The host answers writes in reverse order; each caller must get its own result.
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [Fixtures.session("a", .needsYou(reason: .input))])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let transport = try #require(factory.all.first)

    let ok = Task { try await connection.sendText("hello", sessionId: "a") }
    let rejected = Task { try await connection.sendKey(.escape, sessionId: "a") }
    #expect(await eventually { await transport.sent.count >= 4 })
    #expect(await eventually { store.pendingWrites.count == 2 })
    let requestIds = await transport.sent.compactMap { frame -> (String, Bool)? in
      switch frame {
      case let .sendText(id, _, _, _): (id, true)
      case let .sendKey(id, _, _, _): (id, false)
      default: nil
      }
    }
    let textId = try #require(requestIds.first { $0.1 }?.0)
    let keyId = try #require(requestIds.first { !$0.1 }?.0)
    #expect(textId != keyId)
    await transport.deliver(.writeResult(requestId: keyId, error: WireError(code: .notSupported, message: "no")))
    await transport.deliver(.writeResult(requestId: textId, error: nil))

    try await ok.value
    await #expect(throws: ConnectionError.server(WireError(code: .notSupported, message: "no"))) {
      try await rejected.value
    }
    #expect(store.pendingWrites.isEmpty)
    await connection.stop()
  }

  @Test func writeReceiptDistinguishesNoInputFromRevocationAndUncertainDelivery() throws {
    // Older hosts and other adapters can refuse after a partial action. Only an explicit mark is definitive.
    let legacy = try WireCoding.decoder().decode(
      WireError.self,
      from: Data(#"{"code":"refused","message":"Busy"}"#.utf8)
    )
    #expect(ConnectionError.server(legacy).mayHaveWrittenToSession)
    let busy = WireError(code: .refused, message: String(repeating: "B", count: 400), noSessionInput: true)
    let frame = try WireCoding.decoder().decode(ServerFrame.self, from: WireCoding.wireEncoder().encode(
      ServerFrame.writeResult(requestId: "send", error: busy)
    ))
    guard case let .writeResult("send", error?) = frame else { Issue.record("Missing write receipt"); return }
    let refused = ConnectionError.server(error)
    #expect(!refused.mayHaveWrittenToSession && refused.message == String(repeating: "B", count: 300))
    let revoked = ConnectionError.server(.init(code: .unauthorized, message: "Busy"))
    #expect(!revoked.mayHaveWrittenToSession && revoked
      .message == "The host no longer accepts this device. Pair again.")
    #expect(ConnectionError.timeout.mayHaveWrittenToSession)
    #expect(ConnectionError.server(.init(code: .adapterFailed, message: "Busy")).mayHaveWrittenToSession)
  }

  @Test func unansweredWriteTimesOut() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let started = ContinuousClock.now
    do {
      try await connection.sendText("anyone there?", sessionId: "a")
      Issue.record("Expected the missing receipt to time out")
    } catch {
      #expect(error == .timeout)
      #expect(error.mayHaveWrittenToSession)
    }
    #expect(ContinuousClock.now - started >= .milliseconds(250))
    #expect(store.pendingWrites.isEmpty)
    await connection.stop()
  }

  @Test func writesAreRefusedWhileDisconnected() async {
    #expect(!ConnectionError.notConnected.mayHaveWrittenToSession)
    let store = HostStore()
    let factory = FakeHostFactory { _ in (.transport("refused"), { _ in [] }) }
    let connection = makeConnection(factory, store: store)
    await #expect(throws: ConnectionError.notConnected) {
      try await connection.sendText("queued?", sessionId: "a")
    }
    await connection.start()
    #expect(await eventually { factory.all.count >= 2 })
    await #expect(throws: ConnectionError.notConnected) {
      try await connection.sendText("queued?", sessionId: "a")
    }
    await connection.stop()
  }

  @Test func droppedConnectionFailsPendingWriteInsteadOfResending() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let transport = try #require(factory.all.first)
    let write = Task { try await connection.sendText("once", sessionId: "a") }
    #expect(await eventually { store.pendingWrites.count == 1 })
    await transport.fail(.transport("lost"))
    await #expect(throws: ConnectionError.transport("lost")) {
      try await write.value
    }
    #expect(await eventually { factory.all.count == 2 && store.connection == .live })
    let resent = await factory.all[1].sent.contains { frame in
      if case .sendText = frame {
        return true
      }
      return false
    }
    #expect(!resent)
    await connection.stop()
  }

  @Test func reconnectBacksOffThenReportsOfflineAndRecovers() async {
    let factory = FakeHostFactory { index in
      if index < 3 {
        return (.transport("refused"), { _ in [] })
      }
      return (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        default: []
        }
      })
    }
    let store = HostStore()
    var seen: [ConnectionState] = []
    let connection = makeConnection(factory, store: store)
    await connection.start()
    let reachedLive = await eventually {
      if seen.last != store.connection {
        seen.append(store.connection)
      }
      return store.connection == .live
    }
    #expect(reachedLive)
    #expect(factory.all.count == 4)
    #expect(seen.contains {
      if case .reconnecting = $0 {
        true
      } else {
        false
      }
    })
    #expect(seen.contains {
      if case .offline = $0 {
        true
      } else {
        false
      }
    })
    await connection.stop()
  }

  @Test func subscriptionsAreResentAfterReconnect() async {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await connection.subscribe(sessionId: "a")
    #expect(await eventually {
      await factory.all[0].sent.contains(.subscribe(sessionId: "a", transcript: true, screen: true))
    })
    await connection.reconnectNow()
    #expect(await eventually { factory.all.count == 2 && store.connection == .live })
    #expect(await factory.all[1].sent.contains(.subscribe(sessionId: "a", transcript: true, screen: true)))
    #expect(await factory.all[0].closed)
    await connection.stop()
  }

  @Test func unauthorizedStopsRetrying() async throws {
    let factory = FakeHostFactory { _ in (.unauthorized, { _ in [] }) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .unauthorized })
    try await Task.sleep(for: .milliseconds(100))
    #expect(factory.all.count == 1)
  }

  @Test func refreshAsksForAFullSnapshot() async {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 3, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.lastSeq == 3 })
    await connection.reconnectNow(forceSnapshot: true)
    #expect(await eventually { factory.all.count == 2 && store.connection == .live })
    #expect(await hellos(factory.all[1]) == [expectedHello(lastSeq: nil)])
    await connection.stop()
  }

  @Test func backoffDoublesAndIsCapped() {
    let config = HostConnection.Configuration(backoffBase: .milliseconds(500), backoffMax: .seconds(30), jitter: false)
    #expect(config.backoff(attempt: 1) == .milliseconds(500))
    #expect(config.backoff(attempt: 2) == .seconds(1))
    #expect(config.backoff(attempt: 4) == .seconds(4))
    #expect(config.backoff(attempt: 20) == .seconds(30))
  }
}

extension HostConnectionTests {
  @Test(arguments: [false, true], [false, true])
  func terminalAndAgentMarksAreIndependentHelloOptions(terminal: Bool, marks: Bool) async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: []) }
    let store = HostStore()
    let connection = HostConnection(
      store: store, deviceId: "paired", wantsTerminal: terminal, wantsAgentMarks: marks,
      configuration: Fixtures.fast
    ) { factory.make() }
    await connection.start()
    try #require(await eventually { store.connection == .live })
    let transport = try #require(factory.all.first)
    let hello = try #require(await hellos(transport).first)
    #expect(hello.deviceId == "paired")
    #expect(hello.wantsAgentMarks == (marks ? true : nil))
    #expect((hello.terminalWindow != nil) == terminal)
    #expect(await connection.terminalWindow == hello.terminalWindow)
    await connection.stop()
    #expect(await connection.terminalWindow == nil)
  }
}

private func expectedHello(lastSeq: UInt64?) -> Hello {
  var hello = Hello(deviceId: "device-1", lastSeq: lastSeq)
  hello.agentSearchVersion = 1
  return hello
}

extension HostConnectionTests {
  /// Unpaired while connected: the tap in flight says to pair again, and the app stops retrying at once.
  @Test func unpairingALiveConnectionFailsItsWriteAndStopsRetrying() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let write = Task { try await connection.sendText("once", sessionId: "a") }
    #expect(await eventually { store.pendingWrites.count == 1 })
    await factory.all[0].fail(.unauthorized)
    await #expect(throws: ConnectionError.unauthorized) { try await write.value }
    #expect(ConnectionError.unauthorized.mayHaveWrittenToSession, "the host may have typed it before it closed")
    #expect(await eventually { store.connection == .unauthorized })
    try await Task.sleep(for: .milliseconds(100))
    #expect(factory.all.count == 1)
  }
}
