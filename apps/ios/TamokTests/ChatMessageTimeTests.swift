import Foundation
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ChatMessageTimeTests {
  let date = Date(timeIntervalSince1970: 1_795_795_200)
  let locale = Locale(identifier: "en_GB")
  let calendar = Calendar(identifier: .gregorian)
  let zone = TimeZone.gmt

  @Test func workingTimeUsesOnlyReportedSecondsAndOnlyForLongAnswers() throws {
    var entry = TranscriptEntry(id: "a", role: .assistant, text: "Done", timestamp: date)
    let clock = date.formatted(Date.FormatStyle(time: .shortened, locale: locale, calendar: calendar, timeZone: zone))
    for ms in [nil, -1, 0, 9999] as [Int?] {
      entry.turnDurationMs = ms
      #expect(time(entry)?.caption == clock)
    }
    entry.turnDurationMs = 10000
    #expect(time(entry)?.caption.hasPrefix("Worked ") == true)
    entry.turnDurationMs = 97000
    let answer = try #require(time(entry))
    #expect(answer.caption.hasSuffix(" · " + clock))
    #expect(answer.spoken.contains("1 minute"))
    #expect(answer.spoken.contains("37 seconds"))
    #expect(answer.spoken.contains(answer.full))
    entry.role = .user
    #expect(time(entry)?.caption == clock)
    #expect(time(entry)?.spoken.hasPrefix("Sent ") == true)
    entry.timestamp = nil
    #expect(time(entry) == nil)
  }

  @Test func theClockUsesTheProvidedLocaleAndTimeZone() throws {
    let entry = TranscriptEntry(id: "u", role: .user, text: "Status?", timestamp: date)
    let oslo = try #require(TimeZone(identifier: "Europe/Oslo"))
    let time = try #require(ChatMessageTime(
      entry: entry, locale: Locale(identifier: "nb_NO"), calendar: calendar, timeZone: oslo
    ))
    let style = Date.FormatStyle(
      time: .shortened, locale: Locale(identifier: "nb_NO"), calendar: calendar, timeZone: oslo
    )
    #expect(time.caption == date.formatted(style))
    #expect(time.full.contains("2026"))
  }

  @Test func aLocalMidnightSplitsToolsEvenWhenBothTimesHaveTheSameUTCDate() throws {
    var local = calendar
    local.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
    let first = try #require(ISO8601DateFormatter().date(from: "2026-12-04T22:59:59Z"))
    let second = first.addingTimeInterval(1)
    let entries = [
      TranscriptEntry(id: "a", role: .tool, text: "first", timestamp: first),
      TranscriptEntry(id: "b", role: .tool, text: "second", timestamp: second),
      TranscriptEntry(id: "c", role: .system, text: "undated"),
      TranscriptEntry(id: "d", role: .user, text: "same day", timestamp: second),
    ]
    let rows = ConversationRow.group(entries, calendar: local)
    #expect(rows.map(\.id) == ["a", "b", "c", "d"])
    #expect(rows.compactMap(\.dayHeader) == [local.startOfDay(for: first), local.startOfDay(for: second)])
  }

  private func time(_ entry: TranscriptEntry) -> ChatMessageTime? {
    ChatMessageTime(entry: entry, locale: locale, calendar: calendar, timeZone: zone)
  }
}
