import Foundation
@testable import TamokProtocol
import Testing

/// Subagents (TAM-47): the optional `SessionSummary.subagents` field, the read-only `readSubagent` request and
/// its `subagentTranscript` answer. In their own file and fixtures so other protocol additions do not touch them.
@Suite(.timeLimit(.minutes(5)))
struct SubagentFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let subagents: [SubagentSummary] = [
    SubagentSummary(
      id: "a0a72bd9acbc34799",
      title: "Simplify review: reuse",
      agentType: "general-purpose",
      status: .running,
      activityLine: "$ swift test --filter ParserTests",
      startedAt: sampleDate.addingTimeInterval(-300),
      lastActivityAt: sampleDate.addingTimeInterval(-4)
    ),
    SubagentSummary(
      id: "a5201ab7544cf6865",
      title: "Verify the API docs",
      agentType: "web-fetch",
      status: .done,
      startedAt: sampleDate.addingTimeInterval(-900),
      lastActivityAt: sampleDate.addingTimeInterval(-600)
    ),
    SubagentSummary(id: "ac6ddd09738725747", title: "Simplify round 2: altitude", status: .failed),
  ]

  static let snapshot = ServerFrame.snapshot(
    seq: 21,
    sessions: [
      SessionSummary(
        id: "zmx:supa-0001",
        title: "Fix login redirect",
        agent: "claude",
        source: "zmx",
        cwd: "/Users/example/dev/app",
        state: .working,
        statusSource: .hook,
        updatedAt: sampleDate
      ).withSubagents(subagents),
    ]
  )

  static let request = ClientFrame.readSubagent(
    requestId: "req-9", sessionId: "zmx:supa-0001", subagentId: "a0a72bd9acbc34799"
  )

  static let transcript = ServerFrame.subagentTranscript(SubagentTranscript(
    sessionId: "zmx:supa-0001",
    subagentId: "a0a72bd9acbc34799",
    entries: [
      TranscriptEntry(id: "u1", role: .user, text: "Review the diff for reuse.", timestamp: sampleDate),
      TranscriptEntry(
        id: "t1:0", role: .tool, text: "git diff main", toolName: "Bash", timestamp: sampleDate.addingTimeInterval(2)
      ),
    ]
  ))

  @Test func snapshotWithSubagentsMatchesGoldenFile() throws {
    try GoldenFixture.assert(Self.snapshot, file: "server-subagents.v1.json")
  }

  @Test func readSubagentRequestMatchesGoldenFile() throws {
    try GoldenFixture.assert(Self.request, file: "client-read-subagent.v1.json")
    // An older host cannot decode the request but still finds its requestId and answers notSupported.
    let data = try WireCoding.wireEncoder().encode(Self.request)
    #expect(ClientFrame.requestId(inUndecodable: data) == "req-9")
  }

  @Test func subagentTranscriptMatchesGoldenFileAndHasNoSeq() throws {
    try GoldenFixture.assert(Self.transcript, file: "server-subagent-transcript.v1.json")
    #expect(Self.transcript.seq == nil)
  }

  /// A host that predates subagents sends sessions without the field; they decode with nil and count 0.
  @Test func sessionsWithoutSubagentsStillDecode() throws {
    let golden = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: "server-snapshot.v1.json"))
    guard case let .snapshot(_, sessions) = try WireCoding.decoder().decode(ServerFrame.self, from: golden) else {
      Issue.record("expected a snapshot")
      return
    }
    #expect(sessions.allSatisfy { $0.subagents == nil && $0.runningSubagentCount == 0 })
  }

  @Test func unknownStatusDecodesAsUnknown() throws {
    let json = Data(#"{"id":"a1","title":"x","status":"paused-by-future-version"}"#.utf8)
    let decoded = try WireCoding.decoder().decode(SubagentSummary.self, from: json)
    #expect(decoded.status == .unknown)
  }

  @Test func withSubagentsOrdersRunningFirstThenRecentAndCaps() {
    let base = SessionSummary(
      id: "s", title: "t", agent: "claude", source: "zmx", cwd: nil, state: .idle, statusSource: .hook,
      updatedAt: Self.sampleDate
    )
    var list = (0 ..< 20).map { index in
      SubagentSummary(
        id: "done-\(index)",
        title: String(repeating: "x", count: 500),
        status: .done,
        lastActivityAt: Self.sampleDate.addingTimeInterval(Double(index))
      )
    }
    let longLine = String(repeating: "y", count: 400)
    list.append(SubagentSummary(id: "old-running", title: "r", status: .running, activityLine: longLine))
    let session = base.withSubagents(list)
    let ids = session.subagents?.map(\.id) ?? []
    #expect(ids.count == WireLimits.maxSubagents)
    #expect(ids.first == "old-running", "a running subagent comes first even without timestamps")
    #expect(ids[1] == "done-19", "then the most recently active")
    #expect(session.subagents?.allSatisfy { $0.title.count <= WireLimits.maxPreviewCharacters } == true)
    #expect(session.subagents?.first?.activityLine?.count == WireLimits.maxActivityCharacters)
    #expect(session.runningSubagentCount == 1)
    #expect(base.withSubagents([]).subagents == nil, "an empty list is sent as nil")
  }
}
