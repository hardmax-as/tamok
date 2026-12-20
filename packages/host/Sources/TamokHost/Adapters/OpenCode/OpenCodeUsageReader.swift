import Foundation
import TamokProtocol

/// Passively reads OpenCode V2 usage limits from `/api/experimental/usage/limits` whenever the loopback
/// OpenCode service is already running. Never launches OpenCode and returns an empty list cleanly otherwise.
public actor OpenCodeUsageReader {
  public typealias Fetcher = @Sendable () async -> Data?

  private let fetch: Fetcher
  private let refreshInterval: TimeInterval
  private var cachedWindows: [UsageWindow] = []
  private var lastAttemptAt: Date?

  public init(
    refreshInterval: TimeInterval = 300,
    fetch: Fetcher? = nil
  ) {
    self.refreshInterval = refreshInterval
    self.fetch = fetch ?? {
      guard let service = OpenCodeService.current() else { return nil }
      return try? await service.read("/api/experimental/usage/limits")
    }
  }

  public func read(now: Date) async -> [UsageWindow] {
    if let lastAttemptAt, now >= lastAttemptAt, now.timeIntervalSince(lastAttemptAt) < refreshInterval {
      return cachedWindows
    }
    lastAttemptAt = now
    guard let data = await fetch() else {
      cachedWindows = []
      return []
    }
    let parsed = Self.parse(data, now: now)
    cachedWindows = parsed
    return parsed
  }

  /// Parses OpenCode V2 `/api/experimental/usage/limits` payloads (Go allowance and Console budget objects).
  static func parse(_ data: Data, now: Date) -> [UsageWindow] {
    guard data.count <= 256 * 1024,
          let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return [] }
    let root = (raw["data"] as? [String: Any]) ?? raw
    var windows: [UsageWindow] = []

    if let go = root["go"] as? [String: Any] {
      for (key, minutes) in [("fiveHour", 300), ("rolling", 300), ("weekly", 10080), ("monthly", 43200)] {
        if let bucket = go[key] as? [String: Any],
           let window = parseBucket(bucket, id: "opencode:go:\(key)", plan: "go", defaultMinutes: minutes, now: now)
        {
          windows.append(window)
        }
      }
      if windows.isEmpty,
         let window = parseBucket(go, id: "opencode:go", plan: "go", defaultMinutes: nil, now: now)
      {
        windows.append(window)
      }
    }

    if let list = (root["windows"] ?? root["limits"] ?? root["budgets"]) as? [[String: Any]] {
      for (index, item) in list.prefix(16).enumerated() {
        let label = (item["id"] as? String) ?? (item["name"] as? String) ?? "limit-\(index)"
        if let window = parseBucket(
          item,
          id: "opencode:\(label)",
          plan: item["plan"] as? String,
          defaultMinutes: nil,
          now: now
        ) {
          windows.append(window)
        }
      }
    }
    return windows
  }

  private static func parseBucket(
    _ bucket: [String: Any],
    id: String,
    plan: String?,
    defaultMinutes: Int?,
    now: Date
  ) -> UsageWindow? {
    let percent: Double? = if let pct =
      number(bucket["percentUsed"] ?? bucket["usagePercent"] ?? bucket["utilization"])
    {
      pct <= 1.0 && bucket["utilization"] != nil ? pct * 100.0 : pct
    } else if let used = number(bucket["used"] ?? bucket["spent"]),
              let limit = number(bucket["limit"] ?? bucket["allowance"] ?? bucket["budget"]),
              limit > 0
    {
      min(100.0, max(0.0, (used / limit) * 100.0))
    } else {
      nil
    }
    guard let percent, percent.isFinite else { return nil }
    let clamped = min(100.0, max(0.0, percent))
    let minutes = (bucket["windowMinutes"] as? Int) ?? defaultMinutes
    let resetsAt = parseDate(bucket["resetsAt"] ?? bucket["resetAt"] ?? bucket["renewsAt"])
    return UsageWindow(
      id: id,
      agent: "opencode",
      windowMinutes: minutes,
      percentUsed: clamped,
      resetsAt: resetsAt,
      plan: plan,
      capturedAt: now
    )
  }

  private static func number(_ value: Any?) -> Double? {
    if let double = value as? Double {
      return double
    }
    if let int = value as? Int {
      return Double(int)
    }
    return nil
  }

  private static func parseDate(_ value: Any?) -> Date? {
    if let text = value as? String {
      return ISO8601DateFormatter().date(from: text)
    }
    if let seconds = number(value), seconds > 1_000_000_000 {
      return seconds > 1_000_000_000_000 ? Date(timeIntervalSince1970: seconds / 1000) :
        Date(timeIntervalSince1970: seconds)
    }
    return nil
  }
}
