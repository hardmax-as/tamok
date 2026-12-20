import Foundation
import TamokProtocol

/// Fields consumed from Njunis API v1 GET /plan-usage.
struct NjunisPlanUsage: Decodable {
  struct Source: Decodable {
    let tool: String
    let availability: String
    let windows: [Window]
  }

  struct Window: Decodable {
    let limitId: String
    let limitName: String?
    let planType: String?
    let windowMinutes: Int
    let latestPercent: Double?
    let latestObservedAt: Double
    let resetsAt: Double?

    func reading(agent: String, now: Date) -> UsageWindow {
      let model = limitName.map(UsageLimitParsers.cleanName).flatMap { $0.isEmpty ? nil : $0 }
      let captured = Date(timeIntervalSince1970: latestObservedAt / 1000)
      let reset = resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) }
      let age = now.timeIntervalSince(captured)
      let fresh = (0 ..< UsageWindow.claudeFreshInterval).contains(age)
      let current = fresh && reset.map { $0 > now } != false
      let percent = latestPercent.flatMap { (0 ... 100).contains($0) ? $0 : nil }
      let pool = UsageLimitParsers.cleanName(limitId)
      let id: String
      if agent == "claude" {
        let kind = switch windowMinutes {
        case 10080: model == nil ? "weekly_all" : "weekly_scoped"
        case 300: "session"
        default: String(windowMinutes)
        }
        id = (pool.isEmpty ? "claude:\(kind)" : "claude:pool:\(pool):\(windowMinutes)") + (model.map { ":\($0)" } ?? "")
      } else if agent == "gemini" {
        let kind = switch windowMinutes {
        case 300: "5h"
        case 10080: "weekly"
        default: String(windowMinutes)
        }
        let loweredPool = pool.lowercased()
        let standardPool = loweredPool.isEmpty || [
          "gemini", "antigravity", "gemini-5h", "gemini-weekly", "gemini_5h", "gemini_weekly",
        ].contains(loweredPool)
        id = standardPool ? "gemini:\(kind)" : "gemini:\(pool):\(kind)"
      } else {
        id = "codex:\(pool.isEmpty ? "codex" : pool):\(windowMinutes)"
      }
      var reading = UsageWindow(
        id: id, agent: agent, windowMinutes: windowMinutes, model: model,
        percentUsed: current ? percent : nil,
        resetsAt: reset,
        plan: planType.map(UsageLimitParsers.cleanName), capturedAt: captured
      )
      if agent == "claude" || agent == "gemini", age >= UsageWindow.claudeFreshInterval, let reset, reset > now {
        reading.lastKnownPercent = percent
      }
      return reading
    }
  }

  let sources: [Source]

  func merging(_ native: [UsageWindow], at now: Date) -> [UsageWindow] {
    var result = native
    for (tool, agent) in [("claude_code", "claude"), ("codex", "codex"), ("antigravity", "gemini")] {
      guard let source = sources.first(where: { $0.tool == tool }), source.availability == "observed" else { continue }
      for window in source.windows.prefix(UsageLimitParsers.maxWindowsPerAgent) where window.windowMinutes > 0 {
        let live = window.reading(agent: agent, now: now)
        if agent == "codex" || agent == "gemini", let at = live.capturedAt, now.timeIntervalSince(at) > 86400 {
          continue
        }
        Self.merge(live, into: &result, at: now)
      }
    }
    if result.contains(where: { $0.agent == "claude" && $0.windowMinutes != nil }) {
      result.removeAll { $0.id == UsageLimitParsers.claudeUnknown.id }
    }
    let claude = result.filter { $0.agent == "claude" }
    let codex = result.filter { $0.agent == "codex" }
    let gemini = result.filter { $0.agent == "gemini" }
    let other = result.filter { !["claude", "codex", "gemini"].contains($0.agent) }
    return claude + codex + gemini + other
  }

  private static func merge(_ live: UsageWindow, into result: inout [UsageWindow], at now: Date) {
    guard let index = result.firstIndex(where: { live.matchesAccountWindow($0, now: now) }) else {
      guard result.filter({ $0.agent == live.agent }).count < UsageLimitParsers.maxWindowsPerAgent else { return }
      var distinct = live
      var suffix = 2
      while result.contains(where: { $0.id == distinct.id }) {
        distinct.id = "\(live.id)#\(suffix)"
        suffix += 1
      }
      result.append(distinct)
      return
    }
    let local = result[index]
    let captured = live.capturedAt ?? .distantPast
    let localCapture = local.capturedAt ?? .distantPast
    let preferred = captured > localCapture || (captured == localCapture && live.agent == "claude")
    guard live.observation(at: now).percent != nil,
          local.observation(at: now).percent == nil || preferred else { return }
    var chosen = live
    chosen.id = local.id
    chosen.plan = live.plan ?? local.plan
    result[index] = chosen
  }
}

extension NjunisPlanUsage.Window {
  enum CodingKeys: CodingKey {
    case limitId, limitName, planType, windowMinutes, latestPercent, latestObservedAt, resetsAt
  }

  init(from decoder: Decoder) throws {
    let keys = try decoder.container(keyedBy: CodingKeys.self)
    limitId = try keys.decode(String.self, forKey: .limitId)
    limitName = try keys.decode(String?.self, forKey: .limitName)
    planType = try keys.decode(String?.self, forKey: .planType)
    windowMinutes = try keys.decode(Int.self, forKey: .windowMinutes)
    latestPercent = try keys.decode(Double?.self, forKey: .latestPercent)
    latestObservedAt = try keys.decode(Double.self, forKey: .latestObservedAt)
    // A missing field signals an incompatible response. Only an explicit null allows an unknown reset.
    resetsAt = try keys.decode(Double?.self, forKey: .resetsAt)
  }
}
