import Foundation
@testable import TamokProtocol
import Testing

/// Nested lead/worker parent session metadata (TAM-246).
@Suite(.timeLimit(.minutes(5)))
struct ParentSessionFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static var childUpdate: ServerFrame {
    let session = SessionSummary(
      id: "zmx:worker-0002",
      title: "Worker task",
      agent: "codex",
      source: "zmx",
      cwd: nil,
      state: .working,
      statusSource: .hook,
      updatedAt: sampleDate,
      capabilities: [.readTranscript],
      parentSessionId: "zmx:lead-0001"
    )
    return .sessionUpdated(seq: 41, session: session)
  }

  @Test func childSessionMatchesGoldenFixtureAndRoundTrips() throws {
    try GoldenFixture.assert(Self.childUpdate, file: "server-parent-session.v1.json")
    let data = try WireCoding.wireEncoder().encode(Self.childUpdate)
    let decoded = try WireCoding.decoder().decode(ServerFrame.self, from: data)
    #expect(decoded == Self.childUpdate)
    if case let .sessionUpdated(_, session) = decoded {
      #expect(session.parentSessionId == "zmx:lead-0001")
    } else {
      Issue.record("expected sessionUpdated")
    }
  }

  @Test func legacySessionWithoutParentDecodesAsNil() throws {
    let json = Data("""
    {"id":"zmx:a","title":"Legacy","agent":"claude","source":"zmx","state":{"idle":{}},"statusSource":"hook",
     "updatedAt":"2026-11-27T16:00:00Z","capabilities":3}
    """.utf8)
    let session = try WireCoding.decoder().decode(SessionSummary.self, from: json)
    #expect(session.parentSessionId == nil)
  }

  @Test func nilParentIsOmittedFromWireJSON() throws {
    let session = SessionSummary(
      id: "zmx:a", title: "Root", agent: "claude", source: "zmx", cwd: nil,
      state: .idle, statusSource: .hook, updatedAt: Self.sampleDate
    )
    let text = try String(bytes: WireCoding.wireEncoder().encode(session), encoding: .utf8) ?? ""
    #expect(!text.contains("parentSessionId"))
  }
}
