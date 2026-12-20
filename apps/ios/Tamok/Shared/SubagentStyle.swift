import Foundation
import SwiftUI
import TamokProtocol

/// Texts, colours and symbols for subagents (TAM-47), in the same palette as session states.
enum SubagentStyle {
  static func label(_ status: SubagentSummary.Status) -> String {
    switch status {
    case .running: "Running"
    case .done: "Done"
    case .failed: "Failed"
    case .stopped: "Stopped"
    case .unknown: "Unknown"
    }
  }

  static func color(_ status: SubagentSummary.Status) -> Color {
    switch status {
    case .running: Palette.working
    case .done: Palette.done
    case .failed: Palette.failed
    case .stopped, .unknown: Palette.idle
    }
  }

  static func symbol(_ status: SubagentSummary.Status) -> String {
    switch status {
    case .running: "circle.dotted"
    case .done: "checkmark.circle"
    case .failed: "xmark.octagon.fill"
    case .stopped: "stop.circle.fill"
    case .unknown: "circle"
    }
  }

  /// The row badge: "2 running".
  static func badge(running: Int) -> String {
    "\(running) running"
  }

  static func badgeAccessibility(running: Int) -> String {
    running == 1 ? "1 subagent running" : "\(running) subagents running"
  }

  /// The section header: "4 subagents · 2 running · 1 failed · 1 done".
  static func summary(_ list: [SubagentSummary]) -> String {
    guard !list.isEmpty else { return "No subagents" }
    return [list.count == 1 ? "1 subagent" : "\(list.count) subagents", counts(list)].joined(separator: " · ")
  }

  /// "2 running · 1 failed · 1 done": the non-zero counts, running first.
  static func counts(_ list: [SubagentSummary]) -> String {
    var parts: [String] = []
    for status in [SubagentSummary.Status.running, .failed, .done, .stopped, .unknown] {
      let count = list.count { $0.status == status }
      if count > 0 {
        parts.append("\(count) \(label(status).lowercased())")
      }
    }
    return parts.joined(separator: " · ")
  }

  /// A row's second line: the live activity while running, else the status and how long ago it last acted.
  static func detail(_ subagent: SubagentSummary, now: Date) -> String {
    if subagent.status == .running, let line = subagent.activityLine, !line.isEmpty {
      return line
    }
    guard let last = subagent.lastActivityAt ?? subagent.startedAt else { return label(subagent.status) }
    return "\(label(subagent.status)) · \(SessionFormatting.age(from: last, now: now))"
  }
}
