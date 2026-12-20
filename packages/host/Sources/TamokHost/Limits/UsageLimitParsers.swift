import Foundation
import TamokProtocol

/// Pure parsers for the agents' plan usage limits (TAM-45; docs/STACK.md "Usage limits"). Both inputs are
/// untrusted files: capped by the caller, parsed with `JSONSerialization`, nothing followed or executed,
/// nothing logged. Unknown is nil, never 0 and never a number from an expired window.
public enum UsageLimitParsers {
  public static let maxWindowsPerAgent = 20
  /// Claude Code ignores its own cache after an hour (docs/versions/2026-11-28-claude-usage-cache.md).
  public static let claudeCacheLifetime: TimeInterval = UsageWindow.claudeFreshInterval
  static let maxModelCharacters = 40

  /// The one row shown for Claude Code when there is no usage cache at all.
  public static let claudeUnknown = UsageWindow(
    id: "claude:unknown", agent: "claude", windowMinutes: nil, percentUsed: nil, resetsAt: nil
  )

  // MARK: Codex

  public struct CodexWindow: Equatable, Sendable {
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?
  }

  /// One `rate_limits` object from a rollout's `event_msg` / `token_count` line.
  public struct CodexReading: Equatable, Sendable {
    public var limitID: String
    public var limitName: String?
    public var plan: String?
    public var primary: CodexWindow?
    public var secondary: CodexWindow?
    /// The line's `timestamp`.
    public var at: Date?
  }

  /// The newest reading per `limit_id` in a slice of a rollout, in the order the ids first appear.
  public static func codexReadings(_ data: Data) -> [CodexReading] {
    var order: [String] = []
    var newest: [String: CodexReading] = [:]
    for line in JSONLines.objects(data) {
      guard line["type"] as? String == "event_msg",
            let payload = line["payload"] as? [String: Any],
            payload["type"] as? String == "token_count",
            let limits = payload["rate_limits"] as? [String: Any]
      else { continue }
      let id = (limits["limit_id"] as? String).map { String($0.prefix(64)) } ?? "codex"
      let reading = CodexReading(
        limitID: id,
        limitName: (limits["limit_name"] as? String).map { cleanName($0) },
        plan: (limits["plan_type"] as? String).map { cleanName($0) },
        primary: codexWindow(limits["primary"]),
        secondary: codexWindow(limits["secondary"]),
        at: ISODate.parse(line["timestamp"])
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

  /// One row per window. A window whose `resets_at` has passed is unknown: the old number is about the
  /// previous window.
  public static func codexWindows(_ readings: [CodexReading], now: Date) -> [UsageWindow] {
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

  private static func codexWindow(_ value: Any?) -> CodexWindow? {
    guard let object = value as? [String: Any], let used = (object["used_percent"] as? NSNumber)?.doubleValue,
          used.isFinite
    else { return nil }
    let minutes = (object["window_minutes"] as? NSNumber)?.intValue
    let resets = (object["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
    return CodexWindow(usedPercent: used, windowMinutes: minutes.flatMap { $0 > 0 ? $0 : nil }, resetsAt: resets)
  }

  // MARK: Claude Code

  /// `~/.claude.json` → `cachedUsageUtilization.utilization.limits[]`, one row per entry. Only `limits[]`
  /// is read, never the named codename keys. Two gates: the cache is less than an hour old
  /// (`fetchedAtMs`), and the entry's `resets_at` is in the future; otherwise the row is unknown.
  public static func claudeWindows(_ data: Data, now: Date) -> [UsageWindow] {
    guard let root = JSONLines.object(data),
          let cache = root["cachedUsageUtilization"] as? [String: Any],
          let utilization = cache["utilization"] as? [String: Any],
          let limits = utilization["limits"] as? [[String: Any]]
    else { return [claudeUnknown] }
    let fetched = ISODate.fromMilliseconds(cache["fetchedAtMs"])
    let fresh = fetched.map { now.timeIntervalSince($0) < claudeCacheLifetime && $0 <= now.addingTimeInterval(60) }
      ?? false
    var windows: [UsageWindow] = []
    for entry in limits.prefix(maxWindowsPerAgent) {
      guard let kind = entry["kind"] as? String else { continue }
      let kindName = cleanName(kind)
      let model = scopeModel(entry["scope"])
      let resets = ISODate.parse(entry["resets_at"])
      let percent = (entry["percent"] as? NSNumber)?.doubleValue
      let known = fresh && (resets.map { $0 > now } ?? false) && percent?.isFinite == true
      windows.append(UsageWindow(
        id: "claude:\(kindName)" + (model.map { ":\($0)" } ?? ""),
        agent: "claude",
        windowMinutes: windowMinutes(group: entry["group"] as? String, kind: kindName),
        model: model,
        percentUsed: known ? percent.map(clamp) : nil,
        resetsAt: resets,
        capturedAt: fetched
      ))
    }
    return windows.isEmpty ? [claudeUnknown] : windows
  }

  /// `scope` is null, `{"model": {"display_name": "Fable"}, …}` (Claude Code 2.1.332), or a plain string.
  private static func scopeModel(_ scope: Any?) -> String? {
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

  static func windowMinutes(group: String?, kind: String) -> Int? {
    switch group ?? "" {
    case "weekly": 10080
    case "session": 300
    default: kind.hasPrefix("weekly") ? 10080 : kind.hasPrefix("session") ? 300 : nil
    }
  }

  // MARK: Gemini (Antigravity CLI)

  /// Official `agy usage --json` output (docs/versions/2026-12-08-antigravity-usage-quotas.md).
  /// Reads only the `"Gemini Models"` group (or `gemini-*` buckets), converting `remaining_fraction` in
  /// `0...1` to `percentUsed` in `0...100` (e.g. `0.93` remaining → `7` % used). Epoch-zero reset times
  /// mean no active reset window; already-elapsed future windows report unknown rather than stale numbers.
  public static func geminiWindows(_ data: Data, now: Date) -> [UsageWindow] {
    guard let root = JSONLines.object(data),
          root["status"] as? String == "SUCCESS",
          let command = root["command"] as? [String: Any],
          command["name"] as? String == "usage",
          let payload = command["data"] as? [String: Any],
          let groups = payload["groups"] as? [[String: Any]]
    else { return [] }
    let buckets = geminiBuckets(in: groups)
    var windows: [UsageWindow] = []
    for bucket in buckets.prefix(maxWindowsPerAgent) {
      guard let parsed = geminiWindow(bucket, now: now) else { continue }
      windows.append(parsed)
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

  private static func geminiWindow(_ bucket: [String: Any], now: Date) -> UsageWindow? {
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
    let parsedReset = ISODate.parse(bucket["reset_time"])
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

  // MARK: Helpers

  static func clamp(_ percent: Double) -> Double {
    min(100, max(0, percent))
  }

  /// A model or plan name from a file: printable, one line, capped.
  static func cleanName(_ text: String) -> String {
    let filtered = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    return String(String.UnicodeScalarView(filtered)).oneLine(limit: maxModelCharacters)
  }
}
