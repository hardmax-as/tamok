import Foundation
import TamokProtocol

/// Usage limits from several machines in one list (TAM-55).
///
/// Limits belong to an account (a Claude, ChatGPT, or Google/Gemini login), not to a machine, and two machines
/// signed in to the same account report the same windows. No host tells the app which account it uses, so the
/// rule reads it from the windows themselves:
///
/// 1. Match the quota pool, duration and compatible plans (a missing plan can match a named one).
/// 2. Candidates whose `resetsAt` lie within 5 minutes of each other (or where either is unknown) are the same
///    window: the reading captured last wins (`capturedAt`, else the frame's `asOf`), and a known percentage wins
///    over an unknown one.
/// 3. Candidates that reset at clearly different times are different accounts, and each one stays.
/// 4. A reading whose reset has passed is dropped when a reading of the same window resets later: it is stale.
public nonisolated enum UsageLimitsMerge {
  public static func merged(_ limits: [UsageLimits?], now: Date = Date()) -> UsageLimits? {
    let frames = limits.compactMap(\.self)
    guard !frames.isEmpty else { return nil }
    var kept: [Reading] = []
    for frame in frames {
      for window in frame.windows {
        let reading = Reading(window: window, captured: window.capturedAt ?? frame.asOf)
        if let index = kept.firstIndex(where: { $0.isSameWindow(as: reading, now: now) }) {
          kept[index] = kept[index].preferred(over: reading, now: now)
        } else {
          kept.append(reading)
        }
      }
    }
    var seen: [String: Int] = [:]
    let windows = kept.prefix(UsageLimitsSanitizer.maxWindows).map { reading in
      // A second account's copy of a window gets its own id, so lists keyed by id show both.
      var window = reading.window
      let count = seen[window.id, default: 0]
      seen[window.id] = count + 1
      if count > 0 {
        window.id += "#\(count + 1)"
      }
      return window
    }
    return UsageLimits(windows: windows, asOf: frames.map(\.asOf).max() ?? now)
  }

  struct Reading {
    var window: UsageWindow
    var captured: Date

    func isSameWindow(as other: Reading, now: Date) -> Bool {
      window.matchesAccountWindow(other.window, now: now)
    }

    /// The reading to keep of two that describe the same window.
    func preferred(over other: Reading, now: Date) -> Reading {
      let mineStale = window.resetsAt.map { $0 <= now } ?? false
      let theirsStale = other.window.resetsAt.map { $0 <= now } ?? false
      if mineStale != theirsStale {
        return mineStale ? other : self
      }
      let known = window.observation(at: now).percent != nil
      if known != (other.window.observation(at: now).percent != nil) {
        return known ? self : other
      }
      return other.captured > captured ? other : self
    }
  }
}
