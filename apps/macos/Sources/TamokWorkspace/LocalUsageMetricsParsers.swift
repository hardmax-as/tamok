import Foundation
import TamokProtocol

/// Pure, bounded parsers for local Claude Code, Codex, and Antigravity (`agy`) usage quota files.
nonisolated enum LocalUsageMetricsParsers {
  struct CodexWindow: Equatable, Sendable {
    var usedPercent: Double
    var windowMinutes: Int?
    var resetsAt: Date?
  }

  struct CodexReading: Equatable, Sendable {
    var limitID: String
    var limitName: String?
    var plan: String?
    var primary: CodexWindow?
    var secondary: CodexWindow?
    var at: Date?
  }

  static let maxWindowsPerAgent = 20
  static let maxModelCharacters = 40
  static let claudeCacheLifetime: TimeInterval = UsageWindow.claudeFreshInterval
  static let claudeUnknown = UsageWindow(
    id: "claude:unknown", agent: "claude", windowMinutes: nil, percentUsed: nil, resetsAt: nil
  )

  // MARK: - Codex parser

  static func parseCodexReadings(_ data: Data) -> [CodexReading] {
    var order: [String] = []
    var newest: [String: CodexReading] = [:]
    for line in parseJSONLineObjects(data) {
      guard line["type"] as? String == "event_msg",
            let payload = line["payload"] as? [String: Any],
            payload["type"] as? String == "token_count",
            let limits = payload["rate_limits"] as? [String: Any]
      else { continue }
      let id = (limits["limit_id"] as? String).map { String($0.prefix(64)) } ?? "codex"
      let reading = CodexReading(
        limitID: id,
        limitName: (limits["limit_name"] as? String).map(cleanName),
        plan: (limits["plan_type"] as? String).map(cleanName),
        primary: parseCodexWindow(limits["primary"]),
        secondary: parseCodexWindow(limits["secondary"]),
        at: parseISODate(line["timestamp"])
      )
      if newest[id] == nil {
        guard order.count < maxWindowsPerAgent else { continue }
        order.append(id)
      }
      if let previous = newest[id]?.at, let at = reading.at, at < previous {
        continue
      }
      newest[id] = reading
    }
    return order.compactMap { newest[$0] }
  }

  static func codexWindows(_ readings: [CodexReading], now: Date) -> [UsageWindow] {
    var windows: [UsageWindow] = []
    for reading in readings {
      let model = reading.limitName ?? (reading.limitID == "codex" ? nil : cleanName(reading.limitID))
      for (slot, window) in [("primary", reading.primary), ("secondary", reading.secondary)] {
        guard let window else { continue }
        let current = window.resetsAt.map { $0 > now } ?? false
        windows.append(UsageWindow(
          id: "codex:\(reading.limitID):\(slot)",
          agent: "codex",
          windowMinutes: window.windowMinutes,
          model: model,
          percentUsed: current ? clamp(window.usedPercent) : nil,
          resetsAt: window.resetsAt,
          plan: reading.plan,
          capturedAt: reading.at
        ))
      }
    }
    return Array(windows.prefix(maxWindowsPerAgent))
  }

  private static func parseCodexWindow(_ value: Any?) -> CodexWindow? {
    guard let object = value as? [String: Any],
          let used = (object["used_percent"] as? NSNumber)?.doubleValue,
          used.isFinite
    else { return nil }
    let minutes = (object["window_minutes"] as? NSNumber)?.intValue
    let resets = (object["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
    return CodexWindow(usedPercent: used, windowMinutes: minutes.flatMap { $0 > 0 ? $0 : nil }, resetsAt: resets)
  }

  // MARK: - Gemini parser (`agy usage --json`)

  static func parseGeminiWindows(_ data: Data, now: Date) -> [UsageWindow] {
    guard let root = parseJSONObject(data),
          root["status"] as? String == "SUCCESS",
          let command = root["command"] as? [String: Any],
          command["name"] as? String == "usage",
          let payload = command["data"] as? [String: Any],
          let groups = payload["groups"] as? [[String: Any]]
    else { return [] }
    let buckets = geminiBuckets(in: groups)
    var windows: [UsageWindow] = []
    for bucket in buckets.prefix(maxWindowsPerAgent) {
      if let parsed = parseGeminiWindow(bucket, now: now) {
        windows.append(parsed)
      }
    }
    return windows.enumerated().sorted { lhs, rhs in
      let leftRank = geminiWindowRank(lhs.element)
      let rightRank = geminiWindowRank(rhs.element)
      return leftRank != rightRank ? leftRank < rightRank : lhs.offset < rhs.offset
    }.map(\.element)
  }

  private static func geminiBuckets(in groups: [[String: Any]]) -> [[String: Any]] {
    if let named = groups.first(where: { ($0["name"] as? String) == "Gemini Models" }),
       let buckets = named["buckets"] as? [[String: Any]]
    {
      return buckets
    }
    return groups.flatMap { group -> [[String: Any]] in
      guard let buckets = group["buckets"] as? [[String: Any]] else { return [] }
      return buckets.filter { ($0["id"] as? String)?.lowercased().hasPrefix("gemini-") == true }
    }
  }

  private static func parseGeminiWindow(_ bucket: [String: Any], now: Date) -> UsageWindow? {
    let rawID = (bucket["id"] as? String).map(cleanName)
    let rawWindow = (bucket["window"] as? String)?.lowercased()
    let minutes = geminiWindowMinutes(window: rawWindow, id: rawID)
    let slot: String
    switch minutes {
    case 300?: slot = "5h"
    case 10080?: slot = "weekly"
    default:
      guard let rawID, !rawID.isEmpty else { return nil }
      slot = rawID.hasPrefix("gemini-") ? String(rawID.dropFirst("gemini-".count)) : rawID
    }
    let remaining = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue
    let validRemaining = remaining.flatMap { $0.isFinite && (0 ... 1).contains($0) ? $0 : nil }
    let parsedReset = parseISODate(bucket["reset_time"])
    let activeReset = parsedReset.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
    let expired = activeReset.map { $0 <= now } ?? false
    let used = expired ? nil : validRemaining.map { clamp((1.0 - $0) * 100.0) }
    return UsageWindow(
      id: "gemini:\(slot)",
      agent: "gemini",
      windowMinutes: minutes,
      percentUsed: used,
      resetsAt: expired ? nil : activeReset,
      capturedAt: now
    )
  }

  private static func geminiWindowMinutes(window: String?, id: String?) -> Int? {
    let loweredID = id?.lowercased() ?? ""
    switch window ?? "" {
    case "5h": return 300
    case "weekly": return 10080
    default:
      if loweredID.hasSuffix("-5h") || loweredID == "5h" {
        return 300
      }
      if loweredID.hasSuffix("-weekly") || loweredID == "weekly" {
        return 10080
      }
      return nil
    }
  }

  private static func geminiWindowRank(_ window: UsageWindow) -> Int {
    switch window.windowMinutes {
    case 300?: 0
    case 10080?: 1
    default: 2
    }
  }

  // MARK: - JSON & Sanitization Helpers

  private static func parseJSONObject(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  private static func parseJSONLineObjects(_ data: Data) -> [[String: Any]] {
    var result: [[String: Any]] = []
    for rawLine in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
      if let object = parseJSONObject(Data(rawLine)) {
        result.append(object)
      }
    }
    return result
  }

  private static func parseISODate(_ value: Any?) -> Date? {
    guard let text = value as? String, !text.isEmpty else { return nil }
    let withFractional = ISO8601DateFormatter()
    withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let parsed = withFractional.date(from: text) {
      return parsed
    }
    let standard = ISO8601DateFormatter()
    standard.formatOptions = [.withInternetDateTime]
    return standard.date(from: text)
  }

  private static func dateFromMilliseconds(_ value: Any?) -> Date? {
    guard let ms = (value as? NSNumber)?.doubleValue, ms.isFinite, ms > 0 else { return nil }
    return Date(timeIntervalSince1970: ms / 1000.0)
  }

  private static func clamp(_ percent: Double) -> Double {
    min(100, max(0, percent))
  }

  private static func cleanName(_ text: String) -> String {
    let filtered = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    let singleLine = String(String.UnicodeScalarView(filtered))
      .split(whereSeparator: \.isNewline)
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return String(singleLine.prefix(maxModelCharacters))
  }
}

nonisolated extension LocalUsageMetricsParsers {
  private struct ClaudeFallbackSpec {
    let key: String
    let minutes: Int
    let model: String?
  }

  private struct ClaudeCacheContext {
    let fetched: Date?
    let fresh: Bool
    let stale: Bool
    let now: Date
  }

  private struct ClaudeWindowInput {
    let id: String
    let windowMinutes: Int?
    let model: String?
    let percent: Double?
    let resets: Date?
  }

  private static let claudeFallbackSpecs: [ClaudeFallbackSpec] = [
    ClaudeFallbackSpec(key: "five_hour", minutes: 300, model: nil),
    ClaudeFallbackSpec(key: "seven_day", minutes: 10080, model: nil),
    ClaudeFallbackSpec(key: "seven_day_opus", minutes: 10080, model: "Opus"),
    ClaudeFallbackSpec(key: "seven_day_sonnet", minutes: 10080, model: "Sonnet"),
  ]

  static func parseClaudeWindows(_ data: Data, now: Date) -> [UsageWindow] {
    guard let root = parseJSONObject(data),
          let cache = root["cachedUsageUtilization"] as? [String: Any],
          let utilization = cache["utilization"] as? [String: Any]
    else { return [] }
    let fetched = dateFromMilliseconds(cache["fetchedAtMs"])
    let fresh = fetched.map { now.timeIntervalSince($0) < claudeCacheLifetime && $0 <= now.addingTimeInterval(60) }
      ?? false
    let stale = fetched.map { now.timeIntervalSince($0) >= claudeCacheLifetime } ?? false
    let context = ClaudeCacheContext(fetched: fetched, fresh: fresh, stale: stale, now: now)

    if let limits = utilization["limits"] as? [[String: Any]], !limits.isEmpty {
      let windows = parseClaudeLimitEntries(limits, context: context)
      if !windows.isEmpty {
        return windows
      }
    }
    return parseClaudeFallbackEntries(utilization, context: context)
  }

  private static func parseClaudeLimitEntries(
    _ limits: [[String: Any]], context: ClaudeCacheContext
  ) -> [UsageWindow] {
    var windows: [UsageWindow] = []
    for entry in limits.prefix(maxWindowsPerAgent) {
      guard let kind = entry["kind"] as? String else { continue }
      let kindName = cleanName(kind)
      let model = claudeScopeModel(entry["scope"])
      let input = ClaudeWindowInput(
        id: "claude:\(kindName)" + (model.map { ":\($0)" } ?? ""),
        windowMinutes: claudeWindowMinutes(group: entry["group"] as? String, kind: kindName),
        model: model,
        percent: (entry["percent"] as? NSNumber)?.doubleValue,
        resets: parseISODate(entry["resets_at"])
      )
      windows.append(makeClaudeWindow(input, context: context))
    }
    return windows
  }

  private static func parseClaudeFallbackEntries(
    _ utilization: [String: Any], context: ClaudeCacheContext
  ) -> [UsageWindow] {
    var windows: [UsageWindow] = []
    for spec in claudeFallbackSpecs {
      guard let entry = utilization[spec.key] as? [String: Any] else { continue }
      let percent = ((entry["utilization_precise"] as? NSNumber) ?? (entry["utilization"] as? NSNumber))?.doubleValue
      let input = ClaudeWindowInput(
        id: "claude:\(spec.key)",
        windowMinutes: spec.minutes,
        model: spec.model,
        percent: percent,
        resets: parseISODate(entry["resets_at"])
      )
      windows.append(makeClaudeWindow(input, context: context))
    }
    return windows
  }

  private static func makeClaudeWindow(_ input: ClaudeWindowInput, context: ClaudeCacheContext) -> UsageWindow {
    let openReset = input.resets.map { $0 > context.now } ?? false
    let finitePercent = input.percent.flatMap { $0.isFinite ? clamp($0) : nil }
    var window = UsageWindow(
      id: input.id,
      agent: "claude",
      windowMinutes: input.windowMinutes,
      model: input.model,
      percentUsed: (context.fresh && openReset) ? finitePercent : nil,
      resetsAt: input.resets,
      capturedAt: context.fetched
    )
    if context.stale, openReset, let finitePercent {
      window.lastKnownPercent = finitePercent
    }
    return window
  }

  private static func claudeScopeModel(_ scope: Any?) -> String? {
    if let text = scope as? String, !text.isEmpty {
      return cleanName(text)
    }
    guard let object = scope as? [String: Any] else { return nil }
    if let model = object["model"] as? [String: Any],
       let name = (model["display_name"] as? String) ?? (model["id"] as? String), !name.isEmpty
    {
      return cleanName(name)
    }
    if let name = object["model"] as? String, !name.isEmpty {
      return cleanName(name)
    }
    return nil
  }

  private static func claudeWindowMinutes(group: String?, kind: String) -> Int? {
    switch group ?? "" {
    case "weekly": 10080
    case "session": 300
    default: kind.hasPrefix("weekly") ? 10080 : kind.hasPrefix("session") ? 300 : nil
    }
  }
}
