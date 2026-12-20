import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Parked and snoozed sessions in the inbox (TAM-138).
@Suite(.timeLimit(.minutes(5)))
struct ParkingClientTests {
  static let now = InboxLayoutTests.now
  static let calendar = InboxLayoutTests.calendar

  private static func parked(
    _ id: String,
    _ state: SessionState = .idle,
    until: Date? = nil,
    ago: TimeInterval = 60
  ) -> SessionSummary {
    var session = InboxLayoutTests.session(id, state, ago: ago, repo: InboxLayoutTests.shop)
    session.parking = SessionParking(since: now.addingTimeInterval(-ago), until: until)
    return session
  }

  @Test func parkedSessionsLeaveEveryModeForACollapsedGroupAtTheEnd() {
    let sessions = [
      InboxLayoutTests.session("live", .working, ago: 10, repo: InboxLayoutTests.shop),
      Self.parked("parked"),
      Self.parked("snoozed", .done, until: Self.now.addingTimeInterval(3600)),
      Self.parked("woke", .done, until: Self.now.addingTimeInterval(-1)),
      Self.parked("asks", .needsYou(reason: .question)),
    ]
    for mode in InboxMode.allCases {
      let groups = InboxLayout.make(
        sessions: sessions, catalog: InboxLayoutTests.catalog,
        preferences: InboxPreferences(mode: mode, pinned: ["parked"]), now: Self.now, calendar: Self.calendar
      )
      let parkedGroup = groups.last
      #expect(parkedGroup?.kind == .parked, "mode \(mode)")
      #expect(parkedGroup?.collapsedByDefault == true)
      #expect(Set(parkedGroup?.sessions.map(\.id) ?? []) == ["parked", "snoozed"])
      let elsewhere = groups.dropLast().flatMap(\.sessions).map(\.id)
      #expect(!elsewhere.contains("parked"), "a pinned session that is parked leaves Pinned too")
      #expect(!elsewhere.contains("snoozed"))
      #expect(elsewhere.contains("woke"), "an ended snooze shows before the host clears it")
      #expect(elsewhere.contains("asks"), "a session that needs the user always shows")
    }
  }

  @Test func noParkedGroupWithoutParkedSessions() {
    let groups = InboxLayout.make(
      sessions: [InboxLayoutTests.session("live", .idle, ago: 10)], catalog: nil,
      preferences: InboxPreferences(), now: Self.now, calendar: Self.calendar
    )
    #expect(!groups.contains { $0.kind == .parked })
  }

  @Test func snoozePresetsAreLaterTodayAndNineTomorrow() {
    #expect(SnoozePreset.laterToday.until(from: Self.now, calendar: Self.calendar) == Self.now
      .addingTimeInterval(10800))
    let morning = SnoozePreset.tomorrowMorning.until(from: Self.now, calendar: Self.calendar)
    let parts = Self.calendar.dateComponents([.day, .hour, .minute], from: morning)
    #expect(parts.day == 29)
    #expect(parts.hour == 9)
    #expect(parts.minute == 0)
  }

  @Test func labelsSayParkedOrWhenTheSnoozeEnds() {
    let parked = SessionParking(since: Self.now, until: nil)
    #expect(ParkingLabel.text(parked, now: Self.now, calendar: Self.calendar) == "Parked")
    let later = SessionParking(since: Self.now, until: Self.now.addingTimeInterval(3600))
    #expect(ParkingLabel.text(later, now: Self.now, calendar: Self.calendar).hasPrefix("Snoozed until "))
    let tomorrow = SessionParking(
      since: Self.now, until: SnoozePreset.tomorrowMorning.until(from: Self.now, calendar: Self.calendar)
    )
    #expect(ParkingLabel.text(tomorrow, now: Self.now, calendar: Self.calendar).hasPrefix("Snoozed until tomorrow "))
  }

  @Test func theDemoHostParksSnoozesAndUnparksWithoutTouchingTheSession() async throws {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo-device", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    _ = await eventually { store.connection == .live }
    let before = try #require(store.sessions["demo-notes"])
    #expect(before.capabilities.contains(.park))

    try await connection.park(sessionId: "demo-notes", until: nil)
    _ = await eventually { store.sessions["demo-notes"]?.parking != nil }
    #expect(store.sessions["demo-notes"]?.parking?.until == nil)
    #expect(store.sessions["demo-notes"]?.updatedAt == before.updatedAt, "parking is not activity")

    let until = Date().addingTimeInterval(3600)
    try await connection.park(sessionId: "demo-ci", until: until)
    _ = await eventually { store.sessions["demo-ci"]?.parking != nil }
    try await connection.unpark(sessionId: "demo-notes")
    _ = await eventually { store.sessions["demo-notes"]?.parking == nil }
    #expect(store.sessions["demo-notes"]?.parking == nil)

    await #expect(throws: ConnectionError.self) {
      try await connection.park(sessionId: "demo-auth", until: nil)
    }
    await connection.stop()
  }
}
