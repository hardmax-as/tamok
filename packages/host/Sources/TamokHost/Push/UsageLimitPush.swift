import Foundation
import TamokProtocol

/// Usage-limit alerts (TAM-45). The visible alert names only the agent (from the fixed set), the window
/// length and the threshold: "Codex weekly limit at 80 %", "on <host>". No session data. The model name
/// and the time to reset, read from local files, travel only in the sealed preview (TAM-30).
extension PushPayload {
  static func limitMessage(
    _ alert: UsageLimitAlerts.Alert,
    hostName: String,
    now: Date,
    preview: Bool
  ) -> PushMessage? {
    let agent = limitAgentDisplayName(alert.window.agent)
    let window = windowName(minutes: alert.window.windowMinutes)
    let title = switch alert.kind {
    case let .reached(level): "\(agent) \(window) limit at \(level) %"
    case .reset: "\(agent) \(window) limit reset"
    }
    let host = String(hostName.prefix(maxHostNameCharacters))
    var sealed: PushPreviewContent?
    if preview {
      let model = alert.window.model.map { " · \(PushPreviewText.clean($0, limit: 40))" } ?? ""
      let body = switch alert.kind {
      case .reached:
        alert.window.resetsAt.map { "Resets in \(resetText(from: now, to: $0)), on \(host)" } ?? "on \(host)"
      case .reset:
        "The window is open again, on \(host)"
      }
      sealed = PushPreviewContent(title: title + model, body: body).capped
    }
    return PushMessage(
      body: PushBody(
        aps: .init(alert: .init(title: title, body: "on \(host)"), sound: "default", threadID: "tamok-limits"),
        tamok: .init(host: host, session: nil)
      ),
      preview: sealed,
      relay: RelayPushContent(kind: .limit, agent: alert.window.agent)
    )
  }

  /// Keeps Gemini limit alerts readable without overlapping with general push payload changes.
  private static func limitAgentDisplayName(_ agent: String) -> String {
    let lowered = agent.lowercased()
    if lowered.contains("gemini") || lowered.contains("antigravity") {
      return "Gemini"
    }
    return agentDisplayName(agent)
  }

  /// "5-hour", "weekly", "2-day"; "usage" when the source does not say.
  static func windowName(minutes: Int?) -> String {
    switch minutes {
    case 10080?: "weekly"
    case let minutes? where minutes > 0 && minutes % 1440 == 0: "\(minutes / 1440)-day"
    case let minutes? where minutes > 0 && minutes % 60 == 0: "\(minutes / 60)-hour"
    case let minutes? where minutes > 0: "\(minutes)-minute"
    default: "usage"
    }
  }

  /// "4 d 20 h", "3 h 5 min", "12 min".
  static func resetText(from now: Date, to reset: Date) -> String {
    let minutes = max(0, Int(reset.timeIntervalSince(now) / 60))
    let days = minutes / 1440
    let hours = minutes % 1440 / 60
    if days > 0 {
      return "\(days) d \(hours) h"
    }
    return hours > 0 ? "\(hours) h \(minutes % 60) min" : "\(minutes) min"
  }
}
