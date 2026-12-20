import Foundation
import TamokProtocol

/// The last known usage reading of each window, so the status bar shows "Last 42%" instead of nothing or "Unknown"
/// while a probe has not answered or answered without a value. Readings are kept across launches in Workspace's
/// own UserDefaults. Only windows with a value, a capture time and an open period are kept; no account identifies
/// itself, so they are keyed by window id like everywhere else.
final class LocalUsageLastKnown {
  static let key = "workspace.usage.lastKnown.v1"
  private static let maxWindows = 32
  private static let maxBytes = 64 * 1024
  /// Codex and Gemini readings older than a day are dropped, as `LocalPlanUsageReader` drops them.
  private static let maxCodexGeminiAge: TimeInterval = 86400

  private let defaults: UserDefaults
  private var saved: Data?

  init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  /// The saved readings whose period is still open, as last known values, or nil when none is.
  func restore(now: Date) -> UsageLimits? {
    guard let data = defaults.data(forKey: Self.key), data.count <= Self.maxBytes,
          let windows = try? JSONDecoder().decode([UsageWindow].self, from: data)
    else { return nil }
    saved = data
    let restored = windows.prefix(Self.maxWindows).compactMap { Self.lastKnown($0, at: now) }
    guard let asOf = restored.compactMap(\.capturedAt).max() else { return nil }
    return UsageLimits(windows: restored, asOf: asOf)
  }

  /// Saves the windows worth showing after a restart, only when they changed.
  func save(_ windows: [UsageWindow], now: Date) {
    let known = windows.filter { Self.lastKnown($0, at: now) != nil }.prefix(Self.maxWindows)
    guard let data = try? JSONEncoder().encode(Array(known)), data.count <= Self.maxBytes, data != saved else { return }
    saved = data
    defaults.set(data, forKey: Self.key)
  }

  /// Fills gaps in a fresh read with earlier readings, marked as last known:
  /// - a fresh window without any value (not one that reset) takes the earlier value of the same window id and
  ///   period (resets within 5 minutes, or the fresh window does not know its reset);
  /// - an agent with nothing fresh at all (its probe has not answered or failed) keeps its earlier windows.
  /// A fresh value or reset always wins, and a different window of an agent that reported one is never added, so
  /// an account switch or an early reset cannot bring an old value back.
  static func filling(_ fresh: [UsageWindow], from previous: [UsageWindow], at now: Date) -> [UsageWindow] {
    let earlier = previous.compactMap { lastKnown($0, at: now) }
    guard !earlier.isEmpty else { return fresh }
    var result = fresh
    let reportingAgents = Set(fresh.filter { $0.observation(at: now) != .unknown }.map(\.agent))
    for window in earlier {
      if let index = result.firstIndex(where: { $0.id == window.id }) {
        if result[index].observation(at: now) == .unknown, samePeriod(result[index], window) {
          result[index] = window
        }
      } else if !reportingAgents.contains(window.agent) {
        result.append(window)
      }
    }
    return LocalPlanUsageReader.ordered(result)
  }

  private static func samePeriod(_ fresh: UsageWindow, _ earlier: UsageWindow) -> Bool {
    guard let freshReset = fresh.resetsAt, let earlierReset = earlier.resetsAt else { return true }
    return abs(freshReset.timeIntervalSince(earlierReset)) <= 5 * 60
  }

  /// `window` as a last known reading, or nil when it has no value, no capture time, a closed period, is a Codex or
  /// Gemini reading older than a day, or is a merge's second copy (`<id>#2`), which no later read would replace.
  private static func lastKnown(_ window: UsageWindow, at now: Date) -> UsageWindow? {
    guard !window.id.contains("#"), let captured = window.capturedAt, window.resetsAt.map({ $0 > now }) == true,
          window.agent == "claude" || now.timeIntervalSince(captured) <= maxCodexGeminiAge,
          let percent = window.observation(at: now).percent
    else { return nil }
    var lastKnown = window
    lastKnown.percentUsed = nil
    lastKnown.lastKnownPercent = percent
    return lastKnown
  }
}
