import Foundation
@testable import TamokProtocol
import Testing

/// Parked and snoozed sessions (TAM-138). In their own file and fixtures so other protocol additions do not touch them.
@Suite(.timeLimit(.minutes(5)))
struct ParkingFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let writes: [ClientFrame] = [
    .parkSession(requestId: "park-1", sessionId: "zmx:supa-0002", until: nil),
    .parkSession(requestId: "snooze-1", sessionId: "zmx:supa-0003", until: sampleDate.addingTimeInterval(3 * 3600)),
    .unparkSession(requestId: "unpark-1", sessionId: "zmx:supa-0002"),
  ]

  static var snoozed: ServerFrame {
    var session = SessionSummary(
      id: "zmx:supa-0003",
      title: "Release notes",
      agent: "codex",
      source: "zmx",
      cwd: nil,
      state: .done,
      statusSource: .stateFile,
      updatedAt: sampleDate,
      capabilities: [.readTranscript, .park]
    )
    session.parking = SessionParking(since: sampleDate, until: sampleDate.addingTimeInterval(3 * 3600))
    return .sessionUpdated(seq: 40, session: session)
  }

  @Test func clientWritesMatchTheirFixture() throws {
    try GoldenFixture.assert(Self.writes, file: "client-parking.v1.json")
  }

  @Test func snoozedSessionMatchesItsFixture() throws {
    try GoldenFixture.assert(Self.snoozed, file: "server-parking.v1.json")
  }

  @Test func olderHostsSendNoParkingAndNoCapability() throws {
    let json = Data("""
    {"id":"zmx:a","title":"t","agent":"codex","source":"zmx","state":{"idle":{}},"statusSource":"hook",
     "updatedAt":"2026-11-27T16:00:00Z","capabilities":3}
    """.utf8)
    let session = try WireCoding.decoder().decode(SessionSummary.self, from: json)
    #expect(session.parking == nil)
    #expect(!session.capabilities.contains(.park))
  }

  @Test func parkingHidesUntilTheSnoozeEndsOrTheAgentNeedsTheUser() {
    let now = Self.sampleDate
    let parked = SessionParking(since: now, until: nil)
    let snoozed = SessionParking(since: now, until: now.addingTimeInterval(60))
    for state in [SessionState.idle, .done, .failed, .working, .unknown] {
      #expect(parked.hides(state, at: now))
      #expect(snoozed.hides(state, at: now))
      #expect(!snoozed.hides(state, at: now.addingTimeInterval(60)))
    }
    for reason in [SessionState.NeedsYouReason.permission, .question, .input] {
      #expect(!parked.hides(.needsYou(reason: reason), at: now))
      #expect(!snoozed.hides(.needsYou(reason: reason), at: now))
    }
  }

  @Test func olderHostsCanReadTheRequestIdOfAnUnknownWrite() throws {
    let encoded = try WireCoding.wireEncoder().encode(Self.writes[1])
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "snooze-1")
  }
}
