import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// The app's side of transcript delivery (TAM-179): readable entries survive a frame with one bad entry, a frame
/// with nothing readable becomes an error in its chat and a fresh ask, and a transcript that stopped following
/// its session is asked for again.
@Suite(.timeLimit(.minutes(5)))
struct TranscriptDeliveryClientTests {
  static func json(_ text: String) -> Data {
    Data(text.utf8)
  }

  static let good = #"{"id":"a","role":"assistant","text":"Hello"}"#
  static let unknownRole = #"{"id":"b","role":"robot","text":"From a newer host"}"#

  @Test func oneUnreadableEntryDoesNotLoseTheOthers() {
    let data = Self.json(#"{"transcript":{"sessionId":"s","replace":true,"entries":["# + Self.good + ","
      + Self.unknownRole + "]}}")
    #expect(TranscriptSalvage.outcome(data) == .partial(.transcript(
      sessionId: "s", entries: [TranscriptEntry(id: "a", role: .assistant, text: "Hello")], replace: true
    )))
  }

  @Test func salvageFitsTheWireBudgetIncludingToolOutputAndEnvelope() throws {
    let output = String(repeating: "x", count: WireLimits.maxFrameBytes + 100)
    let tool = #"{"id":"a","role":"tool","text":"ok","toolResult":{"output":"\#(output)","imageIDs":[]}}"#
    let payload = Self.json(#"{"transcript":{"sessionId":"s","replace":true,"entries":[\#(tool)]}}"#)
    guard case let .partial(frame) = TranscriptSalvage.outcome(payload),
          case let .transcript(_, entries, _) = frame
    else {
      Issue.record("Expected a usable partial frame")
      return
    }
    #expect(try WireCoding.wireEncoder().encode(frame).count <= WireLimits.maxFrameBytes)
    #expect(entries.first?.text == "ok")
    #expect(entries.first?.toolResult?.output?.hasSuffix("…") == true)
  }

  @Test func partialHistorySurvivesAppendsUntilFullReplacement() async throws {
    let store = HostStore()
    let entry = TranscriptEntry(id: "a", role: .assistant, text: "Readable")
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("s", .idle)]) }
    let connection = HostConnectionTests().makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await connection.subscribe(sessionId: "s")
    let frame = ServerFrame.transcript(sessionId: "s", entries: [entry], replace: true)
    await connection.apply(frame, partial: true, at: Date())
    await connection.apply(frame, partial: true, at: Date())
    let transport = try #require(factory.all.first)
    #expect(await transport.sent.filter { $0 == .subscribe(sessionId: "s", transcript: true, screen: true) }.count == 2)
    #expect(store.transcript(for: "s") == [entry])
    #expect(store.transcriptState(for: "s") == .partial)
    store.retryTranscript("s")
    store.apply(.transcript(sessionId: "s", entries: [], replace: false))
    #expect(store.transcriptState(for: "s") == .partial)
    await connection.apply(frame, partial: false, at: Date())
    #expect(store.transcriptState(for: "s") == .loaded)
    await connection.stop()
  }

  @Test func aFrameWithNothingReadableNamesItsSession() {
    let data = Self.json(#"{"transcript":{"sessionId":"s","replace":false,"entries":["# + Self.unknownRole + "]}}")
    #expect(TranscriptSalvage.outcome(data) == .damaged(sessionId: "s"))
    #expect(TranscriptSalvage.outcome(Self.json(#"{"earnings":{"x":1}}"#)) == nil)
    #expect(TranscriptSalvage.outcome(Self.json("not json")) == nil)
  }

  @Test func theStoreTellsLoadingFromEmptyFromUnavailable() {
    let store = HostStore()
    #expect(store.transcriptState(for: "s") == .loading)
    store.apply(.transcript(sessionId: "s", entries: [], replace: true))
    #expect(store.transcriptState(for: "s") == .loaded)
    #expect(store.transcript(for: "s").isEmpty)
    let error = WireError(code: .adapterFailed, message: "The host could not read this conversation.")
    store.apply(.transcriptUnavailable(TranscriptUnavailable(sessionId: "s", error: error)))
    #expect(store.transcriptState(for: "s") == .unavailable(message: "The host could not read this conversation."))
    store.retryTranscript("s")
    #expect(store.transcriptState(for: "s") == .loading)
    store.apply(.transcript(sessionId: "s", entries: [], replace: true))
    #expect(store.transcriptState(for: "s") == .loaded)
  }

  func session(activity: Date) -> SessionSummary {
    var session = Fixtures.session("s", .idle)
    session.capabilities = [.readTranscript]
    return session.withInboxRow(InboxRow(lastActivityAt: activity))
  }

  @Test func aTranscriptBehindItsSessionIsStale() {
    let store = HostStore()
    let start = Date(timeIntervalSince1970: 2_000_000)
    let entry = TranscriptEntry(id: "a", role: .assistant, text: "Last night", timestamp: start)
    store.apply(.snapshot(seq: 1, sessions: [session(activity: start)]))
    store.apply(.transcript(sessionId: "s", entries: [entry], replace: true), at: start)
    let later = start.addingTimeInterval(600)
    #expect(store.staleTranscripts(among: ["s"], subscribedAt: [:], at: later, quiet: 60).isEmpty)
    store.apply(.sessionUpdated(seq: 2, session: session(activity: start.addingTimeInterval(300))))
    #expect(store.staleTranscripts(among: ["s"], subscribedAt: [:], at: later, quiet: 60) == ["s"])
    #expect(
      store.staleTranscripts(among: ["s"], subscribedAt: [:], at: start.addingTimeInterval(30), quiet: 60)
        .isEmpty,
      "a frame arrived less than a minute ago"
    )
  }

  @Test func aTranscriptThatNeverArrivedIsStaleAfterTheQuietTime() {
    let store = HostStore()
    let start = Date(timeIntervalSince1970: 2_000_000)
    store.apply(.snapshot(seq: 1, sessions: [session(activity: start)]))
    let asked = ["s": start]
    #expect(store.staleTranscripts(among: ["s"], subscribedAt: asked, at: start.addingTimeInterval(30), quiet: 60)
      .isEmpty)
    #expect(store.staleTranscripts(among: ["s"], subscribedAt: asked, at: start.addingTimeInterval(61), quiet: 60)
      == ["s"])
  }

  @Test func aDamagedFrameShowsTheErrorAndAsksAgainOnce() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("s", .working)]) }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) {
      factory.make()
    }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await connection.subscribe(sessionId: "s")
    let transport = try #require(factory.all.first)
    await transport.fail(.damagedTranscript(sessionId: "s"))
    await transport.fail(.damagedTranscript(sessionId: "s"))
    #expect(await eventually {
      if case .unavailable = store.transcriptState(for: "s") {
        true
      } else {
        false
      }
    })
    func subscribes() async -> Int {
      await transport.sent.count {
        if case .subscribe("s", true, true) = $0 {
          true
        } else {
          false
        }
      }
    }
    #expect(await eventually { await subscribes() == 2 }, "the first subscribe, then one ask again")
    try? await Task.sleep(for: .milliseconds(100))
    #expect(await subscribes() == 2, "asking again is rate-limited")
    #expect(store.connection == .live)
    await connection.stop()
  }

  @Test func aStaleTranscriptIsAskedForAgain() async throws {
    let start = Date(timeIntervalSince1970: 2_000_000)
    var session = Fixtures.session("s", .idle)
    session.capabilities = [.readTranscript]
    let row = session.withInboxRow(InboxRow(lastActivityAt: start.addingTimeInterval(300)))
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [row]) }
    let store = HostStore()
    let now = start.addingTimeInterval(600)
    let connection = HostConnection(
      store: store, deviceId: "device-1", configuration: Fixtures.fast, now: { now },
      makeTransport: { factory.make() }
    )
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await connection.subscribe(sessionId: "s")
    let entry = TranscriptEntry(id: "a", role: .assistant, text: "Last night", timestamp: start)
    store.apply(.transcript(sessionId: "s", entries: [entry], replace: true), at: start)
    await connection.askAgainForStaleTranscripts()
    let transport = try #require(factory.all.first)
    let count = await transport.sent.count {
      if case .subscribe("s", true, true) = $0 {
        true
      } else {
        false
      }
    }
    #expect(count == 2)
    await connection.stop()
  }

  @Test func theDemoHostCanRefuseOneSubscriptionForUITests() async {
    let host = DemoHost(stepDelay: .seconds(60))
    await host.makeTranscriptUnavailable("demo-notes")
    let store = HostStore()
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await connection.subscribe(sessionId: "demo-notes")
    #expect(await eventually {
      if case .unavailable = store.transcriptState(for: "demo-notes") {
        true
      } else {
        false
      }
    })
    store.retryTranscript("demo-notes")
    await connection.subscribe(sessionId: "demo-notes")
    #expect(await eventually { store.transcriptState(for: "demo-notes") == .loaded })
    #expect(!store.transcript(for: "demo-notes").isEmpty)
    await connection.stop()
  }

  @Test func syncLifecycleTracksInitialLoadResyncAndAppends() {
    let store = HostStore()
    #expect(store.isTranscriptSyncing(for: "s"))
    #expect(store.transcriptSyncedRevision(for: "s") == 0)

    let first = TranscriptEntry(id: "a", role: .assistant, text: "Initial")
    store.apply(.transcript(sessionId: "s", entries: [first], replace: true))
    #expect(!store.isTranscriptSyncing(for: "s"))
    #expect(store.transcriptSyncedRevision(for: "s") == 1)

    // Normal live appends keep the calm Live state without re-triggering "Up to date".
    let appended = TranscriptEntry(id: "b", role: .assistant, text: "Follow-up")
    store.apply(.transcript(sessionId: "s", entries: [appended], replace: false))
    #expect(!store.isTranscriptSyncing(for: "s"))
    #expect(store.transcriptSyncedRevision(for: "s") == 1)

    // Explicit sync keeps cached messages visible while waiting for the replacement frame.
    store.beginTranscriptSync("s")
    #expect(store.isTranscriptSyncing(for: "s"))
    #expect(store.transcriptState(for: "s") == .loaded)
    #expect(store.transcript(for: "s").count == 2)

    // An older in-flight append before the replacement does not clear syncing prematurely.
    let mid = TranscriptEntry(id: "c", role: .assistant, text: "In flight")
    store.apply(.transcript(sessionId: "s", entries: [mid], replace: false))
    #expect(store.isTranscriptSyncing(for: "s"))
    #expect(store.transcriptSyncedRevision(for: "s") == 1)

    // Replacement completes the sync cycle and advances the revision.
    store.apply(.transcript(sessionId: "s", entries: [first, appended, mid], replace: true))
    #expect(!store.isTranscriptSyncing(for: "s"))
    #expect(store.transcriptSyncedRevision(for: "s") == 2)

    // Unavailable clears syncing without claiming up-to-date.
    store.beginTranscriptSync("s")
    let error = WireError(code: .adapterFailed, message: "Temporarily unavailable")
    store.apply(.transcriptUnavailable(TranscriptUnavailable(sessionId: "s", error: error)))
    #expect(!store.isTranscriptSyncing(for: "s"))
    #expect(store.transcriptSyncedRevision(for: "s") == 2)
  }

  @Test func reconnectMarksSubscribedTranscriptAsSyncingUntilFreshFrame() async throws {
    let store = HostStore()
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("s", .idle)]) }
    let connection = HostConnectionTests().makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection == .live })

    await connection.subscribe(sessionId: "s")
    #expect(store.isTranscriptSyncing(for: "s"))
    let entry = TranscriptEntry(id: "a", role: .assistant, text: "Before sleep")
    let firstTransport = try #require(factory.all.first)
    await firstTransport.deliver(.transcript(sessionId: "s", entries: [entry], replace: true))
    #expect(await eventually { !store.isTranscriptSyncing(for: "s") && store.transcriptSyncedRevision(for: "s") == 1 })

    // Reconnect re-subscribes and marks the transcript syncing before the host answers.
    await connection.reconnectNow()
    #expect(await eventually { factory.all.count == 2 && store.connection == .live })
    #expect(store.isTranscriptSyncing(for: "s"))
    #expect(store.transcript(for: "s") == [entry])

    let secondTransport = try #require(factory.all.last)
    let newer = TranscriptEntry(id: "b", role: .assistant, text: "After wake")
    await secondTransport.deliver(.transcript(sessionId: "s", entries: [entry, newer], replace: true))
    #expect(await eventually { !store.isTranscriptSyncing(for: "s") && store.transcriptSyncedRevision(for: "s") == 2 })
    #expect(store.transcript(for: "s").count == 2)

    await connection.unsubscribe(sessionId: "s")
    #expect(!store.isTranscriptSyncing(for: "s"))
    await connection.stop()
  }
}
