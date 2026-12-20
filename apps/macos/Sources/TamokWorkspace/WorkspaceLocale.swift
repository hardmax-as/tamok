import Foundation

/// English locale matching Tamok Workspace's English copy so dates, relative durations, percentages, and byte
/// counts never mix system-language formatting into English labels.
nonisolated enum WorkspaceLocale {
  static let english = Locale(identifier: "en_US")

  static func abbreviatedDateTime(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: english))
  }

  static func shortenedTime(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: english))
  }

  static func fileBytes(_ count: Int64) -> String {
    max(0, count).formatted(.byteCount(style: .file).locale(english))
  }
}
