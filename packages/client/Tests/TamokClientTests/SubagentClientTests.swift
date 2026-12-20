import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Subagents on the app side (TAM-47): the store keeps one transcript per subagent, caps everything again,
/// and the demo host has active helpers alongside finished history with readable transcripts.
@Suite(.timeLimit(.minutes(5)))
struct SubagentClientTests {
  func transcript(_ session: String, _ subagent: String, _ texts: [String]) -> ServerFrame {
    .subagentTranscript(SubagentTranscript(
      sessionId: session,
      subagentId: subagent,
      entries: texts.enumerated().map { TranscriptEntry(id: "e\($0.offset)", role: .assistant, text: $0.element) }
    ))
  }

  @Test func storeKeepsEachSubagentsTranscriptAndCapsIt() {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]))
    #expect(store.subagentTranscript(sessionId: "a", subagentId: "a1") == nil, "nil until the host answered")
    let huge = String(repeating: "x", count: WireLimits.maxTextCharacters + 10)
    store.apply(transcript("a", "a1", ["one", huge]))
    store.apply(transcript("a", "a2", ["other"]))
    #expect(store.subagentTranscript(sessionId: "a", subagentId: "a1")?.count == 2)
    #expect(store.subagentTranscript(sessionId: "a", subagentId: "a1")?.last?.text.count == WireLimits
      .maxTextCharacters)
    store.apply(transcript("a", "a1", ["fresh"]))
    #expect(
      store.subagentTranscript(sessionId: "a", subagentId: "a1")?.map(\.text) == ["fresh"],
      "each answer replaces"
    )
    #expect(store.subagentTranscript(sessionId: "a", subagentId: "a2")?.map(\.text) == ["other"])

    store.apply(.sessionRemoved(seq: 2, id: "a"))
    #expect(store.subagentTranscript(sessionId: "a", subagentId: "a1") == nil, "gone with its session")
  }

  @Test func storeCapsSubagentListsFromTheWire() {
    let store = HostStore()
    var session = Fixtures.session("a", .working)
    session.subagents = (0 ..< 30).map {
      SubagentSummary(id: "a\($0)", title: String(repeating: "t", count: 900), status: .running)
    }
    store.apply(.snapshot(seq: 1, sessions: [session]))
    let list = store.sessions["a"]?.subagents ?? []
    #expect(list.count == WireLimits.maxSubagents)
    #expect(list.allSatisfy { $0.title.count <= WireLimits.maxPreviewCharacters })
  }

  @Test func demoParentsKeepActiveAndFinishedSubagentsReadable() async throws {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    #expect(await eventually { store.connection == .live && !store.sessions.isEmpty })

    let parent = try #require(store.sessions[DemoScript.subagentParent])
    #expect(parent.subagents?.count == 12)
    #expect(parent.runningSubagentCount == 2)
    #expect(store.sessions.values.filter { $0.subagents != nil }.count == 2)

    #expect(parent.subagents?.count { $0.status == .done } == 8)
    #expect(parent.subagents?.count { $0.status == .failed } == 2)
    let history = try #require(store.sessions["demo-notes"]?.subagents)
    #expect(history.count == 12 && history.allSatisfy { $0.status == .done })
    let first = try #require(parent.subagents?.first)
    try await connection.readSubagent(sessionId: parent.id, subagentId: first.id)
    let entries = try #require(store.subagentTranscript(sessionId: parent.id, subagentId: first.id))
    #expect(entries.first?.role == .user)
    #expect(entries.contains { $0.role == .tool })

    try await connection.readSubagent(sessionId: "demo-notes", subagentId: "demo-finished-1")
    #expect(store.subagentTranscript(sessionId: "demo-notes", subagentId: "demo-finished-1")?.last?.text
      == "Finished demo check 1.")

    await #expect(throws: ConnectionError.self) {
      try await connection.readSubagent(sessionId: parent.id, subagentId: "a-not-there")
    }
    await connection.stop()
  }
}
