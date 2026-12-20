import Foundation
@testable import TamokProtocol
import Testing

/// `SessionSummary.activeSubagentCount`: subagents the host saw start through hooks and not yet stop. Optional and
/// additive, so older apps ignore it and sessions from older hosts decode with nil.
@Suite(.timeLimit(.minutes(5)))
struct ActiveSubagentFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static var update: ServerFrame {
    var session = SessionSummary(
      id: "rosta_r-0a1b2c3d4e",
      title: "Review the parser",
      agent: "claude",
      agentSessionID: "5f0c2a1e-8d3b-4c7a-9e21-6b4d0f8a2c19",
      source: "rosta",
      cwd: "/Users/example/dev/app",
      state: .idle,
      statusSource: .hook,
      updatedAt: sampleDate
    )
    session.activeSubagentCount = 2
    return .sessionUpdated(seq: 52, session: session)
  }

  @Test func idleSessionWithRunningSubagentsMatchesGoldenFile() throws {
    try GoldenFixture.assert(Self.update, file: "server-active-subagents.v1.json")
  }

  @Test func sessionsFromOlderHostsDecodeWithNil() throws {
    let json = Data("""
    {"id":"zmx:a","title":"Legacy","agent":"claude","source":"zmx","state":{"idle":{}},"statusSource":"hook",
     "updatedAt":"2026-11-27T16:00:00Z","capabilities":3}
    """.utf8)
    let session = try WireCoding.decoder().decode(SessionSummary.self, from: json)
    #expect(session.activeSubagentCount == nil)
    #expect(!session.hasActiveSubagents)
  }

  @Test func nilIsOmittedAndCountsAreCapped() throws {
    var session = SessionSummary(
      id: "zmx:a", title: "Root", agent: "claude", source: "zmx", cwd: nil,
      state: .idle, statusSource: .hook, updatedAt: Self.sampleDate
    )
    let text = try String(bytes: WireCoding.wireEncoder().encode(session), encoding: .utf8) ?? ""
    #expect(!text.contains("activeSubagentCount"))
    session.setActiveSubagents(0)
    #expect(session.activeSubagentCount == nil)
    session.setActiveSubagents(500)
    #expect(session.activeSubagentCount == WireLimits.maxActiveSubagents)
    #expect(session.hasActiveSubagents)
  }
}
