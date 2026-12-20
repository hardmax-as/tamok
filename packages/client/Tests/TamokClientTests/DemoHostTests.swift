import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HostStoreDetailTests {
  func entry(_ id: String, _ text: String) -> TranscriptEntry {
    TranscriptEntry(id: id, role: .assistant, text: text)
  }

  @Test func transcriptAppendsReplacesAndUpdatesById() {
    let store = HostStore()
    store.apply(.transcript(sessionId: "a", entries: [entry("1", "one"), entry("2", "two")], replace: true))
    store.apply(.transcript(sessionId: "a", entries: [entry("2", "two, edited"), entry("3", "three")], replace: false))
    #expect(store.transcript(for: "a").map(\.text) == ["one", "two, edited", "three"])
    store.apply(.transcript(sessionId: "a", entries: [entry("9", "fresh")], replace: true))
    #expect(store.transcript(for: "a").map(\.id) == ["9"])
  }

  @Test func untrustedTextIsCappedAgain() {
    let store = HostStore()
    let huge = String(repeating: "x", count: WireLimits.maxTextCharacters + 500)
    store.apply(.transcript(sessionId: "a", entries: [entry("1", huge)], replace: true))
    #expect(store.transcript(for: "a").first?.text.count == WireLimits.maxTextCharacters)
    var session = Fixtures.session("a", .working)
    session.preview = String(repeating: "p", count: 5000)
    store.apply(.snapshot(seq: 1, sessions: [session]))
    #expect((store.sessions["a"]?.preview?.count ?? 0) <= WireLimits.maxPreviewCharacters)
    let screen = String(repeating: "é", count: WireLimits.maxScreenBytes)
    store.apply(.screen(ScreenSnapshot(sessionId: "a", columns: 80, rows: 24, vt: screen, capturedAt: Date())))
    #expect((store.screens["a"]?.vt.utf8.count ?? .max) <= WireLimits.maxScreenBytes)
  }

  @Test func snapshotDropsDetailOfVanishedSessions() {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [Fixtures.session("a", .working), Fixtures.session("b", .idle)]))
    store.apply(.transcript(sessionId: "b", entries: [entry("1", "x")], replace: true))
    store.apply(.snapshot(seq: 2, sessions: [Fixtures.session("a", .working)]))
    #expect(store.transcripts["b"] == nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct DemoHostTests {
  func live() async -> (HostStore, HostConnection) {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    _ = await eventually { store.connection == .live && !store.sessions.isEmpty }
    return (store, connection)
  }

  @Test func inboxCoversEveryStateInPlanOrder() async {
    let (store, connection) = await live()
    #expect(store.inbox.map(\.id) == ["demo-auth", "demo-cache", "demo-ci", "demo-parser", "demo-notes"])
    #expect(store.sessions["demo-parser"]?.statusSource == .heuristic)
    await connection.stop()
  }

  /// `-TamokDemoEmpty YES`: a live demo Mac with no agents, for the empty inbox.
  @Test func anEmptyDemoIsLiveWithNoSessions() async {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20), empty: true)
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    #expect(await eventually { store.connection == .live })
    #expect(store.sessions.isEmpty)
    await connection.stop()
  }

  @Test func allowRunsTheToolThenFinishes() async throws {
    let (store, connection) = await live()
    await connection.subscribe(sessionId: "demo-auth")
    #expect(await eventually { !store.transcript(for: "demo-auth").isEmpty && store.screens["demo-auth"] != nil })
    try await connection.answer(permissionId: "perm-auth-1", decision: .allow, sessionId: "demo-auth")
    #expect(await eventually { store.sessions["demo-auth"]?.state == .done })
    #expect(store.sessions["demo-auth"]?.pendingPermission == nil)
    #expect(store.transcript(for: "demo-auth").last?.text.contains("48 tests pass") == true)
    await connection.stop()
  }

  @Test func stalePermissionIsRejected() async {
    let (_, connection) = await live()
    await #expect(throws: ConnectionError.server(WireError(code: .stalePrompt, message: "prompt changed"))) {
      try await connection.answer(permissionId: "old", decision: .allow, sessionId: "demo-auth")
    }
    await connection.stop()
  }

  @Test func replyAppearsThenTheAssistantAnswers() async throws {
    let (store, connection) = await live()
    await connection.subscribe(sessionId: "demo-notes")
    try await connection.sendText("Add a migration section", sessionId: "demo-notes")
    #expect(await eventually {
      store.transcript(for: "demo-notes").contains { $0.text == "Add a migration section" }
    })
    #expect(await eventually { store.transcript(for: "demo-notes").last?.text.contains("Got it") == true })
    await connection.stop()
  }

  @Test func questionIsAnsweredByChoice() async throws {
    let (store, connection) = await live()
    try await connection.answer(permissionId: "perm-cache-1", decision: .answer("SQLite"), sessionId: "demo-cache")
    #expect(await eventually { store.sessions["demo-cache"]?.state == .done })
    await connection.stop()
  }
}
