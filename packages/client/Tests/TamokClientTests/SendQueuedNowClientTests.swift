import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Send now on a queued message (TAM-184): one frame without text, and in the demo the waiting message becomes an
/// ordinary message exactly once.
@Suite(.timeLimit(.minutes(5)))
struct SendQueuedNowClientTests {
  nonisolated static func session() -> SessionSummary {
    var session = Fixtures.session("s", .working)
    session.capabilities = [.readTranscript, .sendText, .sendKeys, .sendQueuedNow]
    let entry = TranscriptEntry(id: "q", role: .user, text: "reviewed", kind: .queued)
    session.queueReview = QueueReview(turn: UUID(), entries: [entry])
    return session
  }

  @Test func oneTapSendsOneFrameWithoutText() async throws {
    let session = Self.session()
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [session])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .deliverReviewedQueue(id, _, _, _): [.writeResult(requestId: id, error: nil)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) {
      factory.make()
    }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let instance = UUID()
    let review = try #require(session.queueReview)
    try await connection.sendQueuedNow(sessionId: "s", review: review, terminalInstance: instance)
    let sent = try await #require(factory.all.first).sent
    let writes = sent.filter {
      if case .deliverReviewedQueue = $0 {
        true
      } else {
        false
      }
    }
    #expect(writes.count == 1)
    if case let .deliverReviewedQueue(_, sessionId, sentInstance, sentReview) = writes.first {
      #expect(sessionId == "s" && sentInstance == instance && sentReview == review)
    }
    await connection.stop()
  }

  @Test func aRefusalReachesTheCaller() async throws {
    let session = Self.session()
    let refusal = WireError(code: .notSupported, message: "no", noSessionInput: true)
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [session])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .deliverReviewedQueue(id, _, _, _): [.writeResult(requestId: id, error: refusal)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) {
      factory.make()
    }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let review = try #require(session.queueReview)
    await #expect(throws: ConnectionError.self) { try await connection.sendQueuedNow(sessionId: "s", review: review) }
    await connection.stop()
  }

  @Test func theDemoHandsTheWaitingMessageOverOnce() async throws {
    let host = DemoHost(stepDelay: .milliseconds(10))
    await host.queueDemoMessage(on: "demo-notes")
    let store = HostStore()
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await connection.subscribe(sessionId: "demo-notes")
    #expect(await eventually { store.transcript(for: "demo-notes").last?.kind == .queued })
    #expect(store.sessions["demo-notes"]?.capabilities.contains(.sendQueuedNow) == true)

    let review = try #require(store.sessions["demo-notes"]?.queueReview)
    try await connection.sendQueuedNow(sessionId: "demo-notes", review: review)
    #expect(await eventually {
      store.transcript(for: "demo-notes").contains { $0.text == DemoHost.queuedDemoText && $0.kind == nil }
    })
    let entries = store.transcript(for: "demo-notes")
    #expect(!entries.contains { $0.kind == .queued })
    #expect(entries.count(where: { $0.text == DemoHost.queuedDemoText }) == 1)
    await connection.stop()
  }
}
