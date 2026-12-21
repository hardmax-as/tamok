import Foundation
import SwiftUI
import TamokClient
import TamokProtocol

enum StatusStyle {
  static func label(for state: SessionState) -> String {
    switch state {
    case let .needsYou(reason):
      switch reason {
      case .permission: "Needs approval"
      case .question: "Has a question"
      case .input: "Needs you"
      }
    case .failed: "Failed"
    case .working: "Working"
    case .done: "Done"
    case .idle: "Idle"
    case .unknown: "Unknown"
    }
  }

  /// The inbox section title for a state.
  static func group(for state: SessionState) -> String {
    switch state {
    case .needsYou: "Needs you"
    case .failed: "Failed"
    case .working: "Working"
    case .done: "Done"
    case .idle: "Idle"
    case .unknown: "Unknown"
    }
  }

  static func color(for state: SessionState) -> Color {
    switch state {
    case .needsYou: Palette.needsYou
    case .failed: Palette.failed
    case .working: Palette.working
    case .done: Palette.done
    case .idle, .unknown: Palette.idle
    }
  }

  static func symbol(for state: SessionState) -> String {
    switch state {
    case .needsYou(.permission): "hand.raised.fill"
    case .needsYou(.question): "questionmark.bubble.fill"
    case .needsYou(.input): "text.bubble.fill"
    case .failed: "xmark.octagon.fill"
    case .working: "circle.dotted"
    case .done: "checkmark.circle"
    case .idle: "moon.zzz"
    case .unknown: "circle"
    }
  }

  /// Scraped states are shown as uncertain (docs/PLAN.md phase 1).
  static func isUncertain(_ source: StatusSource) -> Bool {
    source == .heuristic
  }
}

enum AgentStyle {
  static func symbol(for agent: String) -> String {
    switch agent.lowercased() {
    case "claude": "sparkle"
    case "codex": "chevron.left.forwardslash.chevron.right"
    case "opencode": "curlybraces"
    case "gemini", "antigravity", "agy": "sparkles"
    case "pi", "pi-coding-agent": "function"
    case "kimi", "kimi-code": "stairs"
    default: "terminal"
    }
  }

  static func name(for agent: String) -> String {
    switch agent.lowercased() {
    case "claude": "Claude"
    case "codex": "Codex"
    case "opencode": "OpenCode"
    case "gemini", "antigravity", "agy": "Gemini"
    case "pi", "pi-coding-agent": "Pi"
    case "kimi", "kimi-code": "Kimi"
    default: agent.isEmpty ? "Agent" : agent
    }
  }
}

enum SessionFormatting {
  /// "webshop · fix/login-redirect", from the main repo (or cwd) and branch.
  static func repoLine(_ session: SessionSummary) -> String? {
    let repo = repoName(session)
    switch (repo, session.branch) {
    case let (repo?, branch?): return "\(repo) · \(branch)"
    case let (repo?, nil): return repo
    case let (nil, branch?): return branch
    case (nil, nil): return nil
    }
  }

  static func repoName(_ session: SessionSummary) -> String? {
    guard let path = session.repoRoot ?? session.cwd else {
      return nil
    }
    return path.split(separator: "/").last.map(String.init)
  }

  /// Compact age for the inbox: "now", "40s", "3m", "2h", "5d".
  static func age(from date: Date, now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    switch seconds {
    case ..<10: return "now"
    case ..<60: return "\(seconds)s"
    case ..<3600: return "\(seconds / 60)m"
    case ..<86400: return "\(seconds / 3600)h"
    default: return "\(seconds / 86400)d"
    }
  }

  static func clock(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
  }
}
