import Foundation
import TamokProtocol

/// The snooze choices an inbox offers (TAM-138). The device picks the instant in its own time zone; the host stores
/// only that instant.
public nonisolated enum SnoozePreset: String, CaseIterable, Identifiable, Sendable {
  case laterToday
  case tomorrowMorning

  public var id: String {
    rawValue
  }

  public var label: String {
    switch self {
    case .laterToday: "Later Today"
    case .tomorrowMorning: "Tomorrow Morning"
    }
  }

  /// Three hours from now, or 09:00 tomorrow.
  public func until(from now: Date, calendar: Calendar = .current) -> Date {
    switch self {
    case .laterToday:
      return now.addingTimeInterval(3 * 3600)
    case .tomorrowMorning:
      let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
      return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }
  }
}

public nonisolated enum ParkingLabel {
  /// "Parked" or "Snoozed until 14:00" ("… tomorrow 09:00" and so on through the calendar's relative day names).
  public static func text(_ parking: SessionParking, now: Date, calendar: Calendar = .current) -> String {
    guard let until = parking.until else { return "Parked" }
    let time = until.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(until, inSameDayAs: now) {
      return "Snoozed until \(time)"
    }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(until, inSameDayAs: tomorrow) {
      return "Snoozed until tomorrow \(time)"
    }
    return "Snoozed until \(until.formatted(date: .abbreviated, time: .shortened))"
  }
}
