import SwiftUI
import TamokProtocol

struct ChatMessageTime {
  let caption: String
  let full: String
  let spoken: String

  init?(entry: TranscriptEntry, locale: Locale, calendar: Calendar, timeZone: TimeZone) {
    guard let date = entry.timestamp, entry.role == .assistant || entry.role == .user else { return nil }
    let clock = Date.FormatStyle(time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone)
    let detail = Date.FormatStyle(
      date: .complete, time: .standard, locale: locale, calendar: calendar, timeZone: timeZone
    )
    let time = date.formatted(clock)
    full = date.formatted(detail)
    let action = entry.role == .user ? "Sent" : "Finished"
    if entry.role == .assistant, let ms = entry.turnDurationMs, ms >= 10000 {
      let duration = Duration.seconds(ms / 1000)
      let compact = duration.formatted(.units(width: .abbreviated).locale(locale))
      let expanded = duration.formatted(.units(width: .wide).locale(locale))
      caption = "Worked \(compact) · \(time)"
      spoken = "\(action) \(full). Worked \(expanded)."
    } else {
      caption = time
      spoken = "\(action) \(full)."
    }
  }
}

struct ChatDayHeader: View {
  let day: Date
  let today: Date
  @Environment(\.locale) private var locale
  @Environment(\.calendar) private var calendar
  @Environment(\.timeZone) private var timeZone

  var body: some View {
    label(relativeTo: today)
      .font(.hanken(.caption, weight: .semibold))
      .foregroundStyle(Palette.inkSecondary)
      .frame(maxWidth: .infinity)
      .accessibilityAddTraits(.isHeader)
  }

  private func label(relativeTo now: Date) -> Text {
    var local = calendar
    local.timeZone = timeZone
    if local.isDate(day, inSameDayAs: now) {
      return Text("Today")
    }
    if let yesterday = local.date(byAdding: .day, value: -1, to: now), local.isDate(day, inSameDayAs: yesterday) {
      return Text("Yesterday")
    }
    let style = Date.FormatStyle(date: .long, locale: locale, calendar: local, timeZone: timeZone)
    return Text(verbatim: day.formatted(style))
  }
}
