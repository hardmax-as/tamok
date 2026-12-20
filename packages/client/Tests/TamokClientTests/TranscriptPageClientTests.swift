import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// "Load earlier" in the app (TAM-179): pages go in front without duplicates, a replace keeps the paged history,
/// an unreadable entry does not lose its page, and the connection asks with the oldest entry it holds.
@Suite(.timeLimit(.minutes(5)))
struct TranscriptPageClientTests {
  nonisolated static func entries(_ range: Range<Int>) -> [TranscriptEntry] {
    range.map { TranscriptEntry(id: "e\($0)", role: .assistant, text: "message \($0)") }
  }

  nonisolated static func page(
    _ range: Range<Int>,
    before: String?,
    hasEarlier: Bool,
    id: String = "r"
  ) -> ServerFrame {
    .transcriptPage(TranscriptPage(
      requestId: id, sessionId: "s", before: before, entries: entries(range), hasEarlier: hasEarlier
    ))
  }

  nonisolated static func pagedSession() -> SessionSummary {
    var session = Fixtures.session("s", .idle)
    session.capabilities = [.readTranscript, .readTranscriptPages]
    return session
  }

  @Test func aPageGoesInFrontWithoutDuplicates() {
    let store = HostStore()
    store.apply(.transcript(sessionId: "s", entries: Self.entries(50 ..< 60), replace: true))
    #expect(store.earlierTranscript(for: "s") == .unknown)
    store.apply(Self.page(45 ..< 52, before: "e50", hasEarlier: true))
    #expect(store.transcript(for: "s").map(\.id) == Self.entries(45 ..< 60).map(\.id))
    #expect(store.earlierTranscript(for: "s") == .available)
    store.apply(Self.page(40 ..< 45, before: "e45", hasEarlier: false))
    #expect(store.transcript(for: "s").first?.id == "e40")
    #expect(store.earlierTranscript(for: "s") == .exhausted)
  }

  @Test func aPageThatNoLongerJoinsUpIsDropped() {
    let store = HostStore()
    store.apply(.transcript(sessionId: "s", entries: Self.entries(50 ..< 60), replace: true))
    store.apply(Self.page(30 ..< 40, before: "e40", hasEarlier: true))
    #expect(store.transcript(for: "s").first?.id == "e50")
    #expect(store.transcriptBook.wasAnswered("r"))
  }

  @Test func aReplaceKeepsThePagedHistoryOlderThanItsFirstEntry() {
    let store = HostStore()
    store.apply(.transcript(sessionId: "s", entries: Self.entries(50 ..< 60), replace: true))
    store.apply(Self.page(40 ..< 50, before: "e50", hasEarlier: true))
    store.apply(.transcript(sessionId: "s", entries: Self.entries(52 ..< 62), replace: true))
    #expect(store.transcript(for: "s").map(\.id) == Self.entries(40 ..< 62).map(\.id))
    // A replace that does not meet the held entries drops the paged history and offers the control again.
    store.apply(.transcript(sessionId: "s", entries: Self.entries(90 ..< 95), replace: true))
    #expect(store.transcript(for: "s").map(\.id) == Self.entries(90 ..< 95).map(\.id))
    #expect(store.earlierTranscript(for: "s") == .unknown)
  }

  @Test func pagedSessionsKeepMoreEntriesUpToTheirOwnCap() {
    let store = HostStore()
    let cap = HostStore.maxPagedTranscriptEntries
    store.apply(.transcript(sessionId: "s", entries: Self.entries(cap ..< cap + 400), replace: true))
    store.apply(Self.page(cap - 300 ..< cap, before: "e\(cap)", hasEarlier: true))
    #expect(store.transcript(for: "s").count == 700)
    store.apply(.transcript(sessionId: "s", entries: Self.entries(cap + 400 ..< cap + 410), replace: false))
    #expect(store.transcript(for: "s").count == 710, "appends no longer trim a paged session to the live cap")
    store.apply(Self.page(0 ..< cap - 300, before: "e\(cap - 300)", hasEarlier: true))
    #expect(store.transcript(for: "s").count == cap)
    #expect(store.earlierTranscript(for: "s") == .exhausted, "at the app's cap nothing more is offered")
  }

  @Test func damagedPageOnlyIdentifiesTheFailedRequest() {
    let data = Data((#"{"transcriptPage":{"_0":{"requestId":"r","sessionId":"s","before":"e5","hasEarlier":true,"#
        + #""entries":[{"id":"e4","role":"assistant","text":"ok"},{"id":"e3","role":"robot","text":"new"}]}}}"#).utf8)
    #expect(TranscriptSalvage.outcome(data) == .partial(.transcriptPage(TranscriptPage(
      requestId: "r", sessionId: "s", before: nil, entries: [], hasEarlier: true
    ))))
  }

  @Test func partialPageLeavesOldestEntryAvailableForRetry() async throws {
    let session = Self.pagedSession()
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [session]) }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    defer { Task { await connection.stop() } }
    #expect(await eventually { store.connection == .live })
    store.apply(.transcript(sessionId: "s", entries: Self.entries(5 ..< 7), replace: true))
    let read = Task { try await connection.loadEarlierTranscript(sessionId: "s") }
    let transport = try #require(factory.all.first)
    #expect(await eventually {
      await transport.sent.contains {
        if case .readTranscriptPage = $0 {
          true
        } else {
          false
        }
      }
    })
    let ids = await transport.sent.compactMap { frame -> String? in
      if case let .readTranscriptPage(id, _, _) = frame {
        return id
      }
      return nil
    }
    let id = try #require(ids.first)
    await connection.apply(Self.page(1 ..< 4, before: "e5", hasEarlier: true, id: id), partial: true, at: Date())
    await transport.deliver(.writeResult(requestId: id, error: nil))
    await #expect(throws: ConnectionError.self) { try await read.value }
    #expect(store.transcript(for: "s").first?.id == "e5")
    guard case let .failed(message) = store.earlierTranscript(for: "s") else {
      Issue.record("Expected a retryable partial page")
      return
    }
    #expect(message.contains("partially"))
  }

  @Test func theConnectionAsksWithTheOldestEntryAndAppliesThePage() async throws {
    let session = Self.pagedSession()
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [session])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .readTranscriptPage(id, _, before):
          [Self.page(40 ..< 50, before: before, hasEarlier: false, id: id), .writeResult(requestId: id, error: nil)]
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
    store.apply(.transcript(sessionId: "s", entries: Self.entries(50 ..< 60), replace: true))
    try await connection.loadEarlierTranscript(sessionId: "s")
    let sent = try await #require(factory.all.first).sent
    #expect(sent.contains {
      if case .readTranscriptPage(_, "s", "e50") = $0 {
        true
      } else {
        false
      }
    })
    #expect(store.transcript(for: "s").first?.id == "e40")
    #expect(store.earlierTranscript(for: "s") == .exhausted)
    await connection.stop()
  }

  @Test func aRequestAnsweredWithoutAPageIsReported() async throws {
    let session = Self.pagedSession()
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [session])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .readTranscriptPage(id, _, _): [.writeResult(requestId: id, error: nil)]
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
    await #expect(throws: ConnectionError.self) { try await connection.loadEarlierTranscript(sessionId: "s") }
    #expect(store.earlierTranscript(for: "s") == .failed(message: "Earlier messages could not be read."))
    await connection.stop()
  }

  @Test func theDemoHostPagesALongHistory() async {
    let host = DemoHost(stepDelay: .seconds(60))
    await host.makeLongTranscript("demo-notes", count: 100)
    let store = HostStore()
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await connection.subscribe(sessionId: "demo-notes")
    #expect(await eventually { store.transcript(for: "demo-notes").count == DemoHost.liveWindow })
    try? await connection.loadEarlierTranscript(sessionId: "demo-notes")
    #expect(store.transcript(for: "demo-notes").count == 2 * DemoHost.liveWindow)
    #expect(store.earlierTranscript(for: "demo-notes") == .available)
    await connection.stop()
  }
}
