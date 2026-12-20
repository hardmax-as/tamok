import SwiftUI
import TamokClient
import TamokProtocol

/// The PR state and number, followed by the CI ring and any failure count.
struct PullRequestBadgeView: View {
  let sessionId: String
  let badge: PullRequestBadge
  var opensSheet = false
  var loadDetails: (@MainActor () async throws -> PullRequestBadge?)?

  @State private var showingChecks = false

  var body: some View {
    if opensSheet {
      Button { showingChecks = true } label: { content }
        .buttonStyle(.borderless)
        .sheet(isPresented: $showingChecks) { PullRequestSheet(badge: badge, loadDetails: loadDetails) }
    } else {
      content
    }
  }

  private var content: some View {
    HStack(spacing: 3) {
      PullRequestIcon(state: badge.state)
        .font(.caption2)
      Text(verbatim: "#\(badge.number)")
        .monospacedDigit()
      if let checks = badge.checks, checks != .unknown {
        ElvCheckMark(checks).font(.caption2)
        if checks == .failing, let count = badge.failingCount {
          Text("\(count)")
        }
      }
    }
    .font(.mono(.caption2, weight: .semibold))
    .fixedSize(horizontal: true, vertical: false)
    .foregroundStyle(badge.state == .open ? checkColor : Palette.idle)
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(Palette.card, in: .capsule)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Self.label(badge))
    .accessibilityIdentifier("pr-\(sessionId)")
  }

  private var checkColor: Color {
    switch badge.checks {
    case .failing?: Palette.failed
    case .pending?: Palette.needsYou
    case .passing?: Palette.working
    case .unknown?, nil: Palette.idle
    }
  }

  static func label(_ badge: PullRequestBadge) -> String {
    let state = switch badge.state {
    case .open: "open"
    case .draft: "draft"
    case .merged: "merged"
    case .closed: "closed"
    case .unknown: "unknown state"
    }
    let checks = switch badge.checks {
    case .failing?: ", checks failing" + (badge.failingCount.map { $0 == 1 ? ", 1 check" : ", \($0) checks" } ?? "")
    case .pending?: ", checks running"
    case .passing?: ", checks passing"
    case .unknown?, nil: ""
    }
    return "Pull request \(badge.number), \(state)\(checks)"
  }
}
