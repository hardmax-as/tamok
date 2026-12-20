import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PushRoutingTests {
  @Test func tokenIsLowercaseHexTwoCharactersPerByte() {
    #expect(PushToken.hex(Data([0x00, 0x0F, 0xA0, 0xFF, 0x7E])) == "000fa0ff7e")
    #expect(PushToken.hex(Data()) == "")
    #expect(PushToken.hex(Data(repeating: 0xAB, count: 32)).count == 64)
  }

  @Test func readsOnlyAWellFormedSessionReference() {
    let reference = PushReference.forSession("zmx:supa-0001")
    let payload: [AnyHashable: Any] = [
      "aps": ["alert": ["title": "Claude needs you", "body": "on example-mac"]],
      "tamok": ["host": "example-mac", "session": reference],
    ]
    #expect(PushPayloadReader.sessionReference(in: payload) == reference)
    // A test push has no session; raw ids, odd shapes and other apps' payloads are ignored.
    #expect(PushPayloadReader.sessionReference(in: ["tamok": ["host": "example-mac"]]) == nil)
    #expect(PushPayloadReader.sessionReference(in: ["tamok": ["session": "zmx:supa-0001"]]) == nil)
    #expect(PushPayloadReader.sessionReference(in: ["tamok": ["session": 42]]) == nil)
    #expect(PushPayloadReader.sessionReference(in: ["tamok": "x"]) == nil)
    #expect(PushPayloadReader.sessionReference(in: ["aps": [:]]) == nil)
  }

  @Test func matchesAReferenceToAKnownSession() {
    let sessions = [Fixtures.session("zmx:a", .working), Fixtures.session("herdr:pane-2", .idle)]
    #expect(PushRouting.sessionId(for: PushReference.forSession("herdr:pane-2"), in: sessions) == "herdr:pane-2")
    #expect(PushRouting.sessionId(for: PushReference.forSession("zmx:gone"), in: sessions) == nil)
  }

  @Test func foregroundPushForTheOpenSessionShowsNothing() {
    let open = PushReference.forSession("zmx:a")
    #expect(PushRouting.presentation(reference: open, viewing: "zmx:a") == .none)
    #expect(PushRouting.presentation(reference: open, viewing: "zmx:b") == .banner)
    #expect(PushRouting.presentation(reference: open, viewing: nil) == .banner)
    #expect(PushRouting.presentation(reference: nil, viewing: "zmx:a") == .banner, "test pushes always show")
  }

  @Test func waitsForTheNextSnapshotThenGivesUp() async {
    let store = HostStore()
    let reference = PushReference.forSession("zmx:late")
    let waiting = Task { await PushRouting.waitForSession(reference: reference, in: store, poll: .milliseconds(10)) }
    try? await Task.sleep(for: .milliseconds(50))
    store.apply(.snapshot(seq: 1, sessions: [Fixtures.session("zmx:late", .needsYou(reason: .permission))]))
    #expect(await waiting.value == "zmx:late")

    let missing = await PushRouting.waitForSession(
      reference: PushReference.forSession("zmx:never"),
      in: store,
      timeout: .milliseconds(80),
      poll: .milliseconds(10)
    )
    #expect(missing == nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HostConnectionPushTests {
  func makeConnection(_ factory: FakeHostFactory, store: HostStore) -> HostConnection {
    HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) { factory.make() }
  }

  @Test func pushTokenAndViewingAreSentOnEveryConnect() async {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    // Known before the first connect (cold launch): sent right after hello.
    await connection.setActivityToken("activity", environment: .sandbox, active: true)
    await connection.setPushToken("abcd", environment: .sandbox)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    // Sent once the host's first frame shows it pushes directly (TAM-147).
    #expect(await eventually { await factory.all[0].sent.contains(.registerPushToken(
      token: "abcd",
      environment: .sandbox
    )) })

    await connection.setViewing("a")
    await connection.setViewing("a") // unchanged: not sent twice
    #expect(await eventually { await factory.all[0].sent.contains(.viewing(sessionId: "a")) })
    #expect(await factory.all[0].sent.count { $0 == .viewing(sessionId: "a") } == 1)

    await connection.reconnectNow()
    #expect(await eventually { factory.all.count == 2 && store.connection == .live })
    #expect(await eventually {
      await factory.all[1].sent.contains(.registerPushToken(token: "abcd", environment: .sandbox))
    })
    let resent = await factory.all[1].sent
    #expect(resent.first.map {
      if case .hello = $0 {
        true
      } else {
        false
      }
    } == true)
    #expect(resent.contains(.registerPushToken(token: "abcd", environment: .sandbox)))
    #expect(resent.contains(.viewing(sessionId: "a")))
    #expect(resent.contains(.liveActivityToken(token: "activity", environment: .sandbox, active: true)))

    await connection.setViewing(nil)
    #expect(await eventually { await factory.all[1].sent.contains(.viewing(sessionId: nil)) })
    await connection.reconnectNow()
    #expect(await eventually { factory.all.count == 3 && store.connection == .live })
    #expect(await !factory.all[2].sent.contains {
      if case .viewing = $0 {
        true
      } else {
        false
      }
    })
    await connection.stop()
  }

  @Test func desktopFocusRenewsOnItsLiveConnectionAndIsNeverReplayed() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.liveID != nil })
    let liveID = try #require(store.liveID)
    let focus = ClientFrame.viewing(sessionId: nil, focusedTerminal: "a")
    await connection.reportDesktopFocus("a", liveID: liveID)
    await connection.reportDesktopFocus("a", liveID: liveID)
    await connection.reportDesktopFocus(nil, liveID: liveID)
    #expect(await factory.all[0].sent.filter {
      if case .viewing = $0 {
        true
      } else {
        false
      }
    }
      == [focus, focus, .viewing(sessionId: nil)])
    await connection.reportDesktopFocus("a", liveID: liveID)
    await connection.reconnectNow()
    #expect(await eventually { factory.all.count == 2 && store.liveID != nil && store.liveID != liveID })
    await connection.reportDesktopFocus("a", liveID: liveID)
    #expect(await !factory.all[1].sent.contains(focus))
    await connection.stop()
  }

  @Test func aTestPushWaitsForItsWriteResult() async throws {
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .requestTestPush(requestId):
          [.writeResult(requestId: requestId, error: WireError(code: .rateLimited, message: "Slow down"))]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await #expect(throws: ConnectionError.server(WireError(code: .rateLimited, message: "Slow down"))) {
      try await connection.requestTestPush()
    }
    #expect(store.pendingWrites.isEmpty, "a test push is not a session write")
    await connection.stop()
    await #expect(throws: ConnectionError.notConnected) { try await connection.requestTestPush() }
  }

  @Test func demoHostAnswersTestPushWithoutSendingAnything() async throws {
    let store = HostStore()
    let host = DemoHost()
    let connection = HostConnection(store: store, deviceId: "demo", makeTransport: host.transportFactory())
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await #expect(throws: ConnectionError.self) { try await connection.requestTestPush() }
    await connection.stop()
  }
}
