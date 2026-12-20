import AppKit
import SwiftUI
import TamokProtocol

/// The quiet marks a sidebar checkout row shows for the agents working in it (TAM-197): "zzz" while they are all
/// idle, and a dot for activity the user has not seen.
struct CheckoutActivity: Equatable {
  enum Unseen: Equatable {
    /// A message since the row was last open: a finished turn, a reply, new output.
    case activity
    /// An agent waits for the user and the row has not been open since it started waiting.
    case needsYou

    var color: Color {
      switch self {
      case .activity: CheckoutActivity.unseenActivity
      case .needsYou: CheckoutActivity.ember
      }
    }
  }

  /// Neutral unseen-activity dot adapted for both Dark/Tamokdalen and Light backdrops.
  static let unseenActivity = Color(nsColor: NSColor(name: "CheckoutUnseenActivity") { appearance in
    if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
      NSColor(white: 0.85, alpha: 1)
    } else {
      NSColor(white: 0.35, alpha: 1)
    }
  })

  /// The orange of a session that needs you, the only colour among these marks.
  static let ember = Color(red: 0.96, green: 0.58, blue: 0.26)

  var idle = false
  var unseen: Unseen?

  init(idle: Bool = false, unseen: Unseen? = nil) {
    self.idle = idle
    self.unseen = unseen
  }

  /// `sessions` are the host's sessions in this checkout, read with the iPhone inbox's status model. `seen` is when
  /// the row was last open in the main area, or nil while it is.
  init(sessions: [SessionSummary], seen: Date?) {
    idle = !sessions.isEmpty && sessions.allSatisfy { $0.state == .idle || $0.state == .done }
    guard let seen else { return }
    if sessions.contains(where: { $0.isNeedsYou && $0.updatedAt > seen }) {
      unseen = .needsYou
    } else if sessions.contains(where: { ($0.inboxRow?.lastActivityAt).map { $0 > seen } == true }) {
      unseen = .activity
    }
  }

  /// The agent sessions that belong to the checkout at `path`. A session belongs to the most specific of `checkouts`
  /// that holds its folder, compared by whole path components: an agent in `checkout/packages/host` counts for
  /// `checkout`, one in a worktree inside the main checkout counts for that worktree, and `checkout-feature` is
  /// another folder. A plain shell is not an agent and counts for no row.
  static func sessions(
    _ sessions: some Sequence<SessionSummary>, for path: String, among checkouts: Set<String>
  ) -> [SessionSummary] {
    let candidates = checkouts.union([path])
    return sessions.filter { session in
      guard session.agent != "shell", let cwd = session.cwd else { return false }
      return owner(of: cwd, among: candidates) == path
    }
  }

  static func owner(of folder: String, among checkouts: Set<String>) -> String? {
    checkouts.filter { checkout in
      folder == checkout || folder.hasPrefix(checkout.hasSuffix("/") ? checkout : checkout + "/")
    }
    .max { $0.utf8.count < $1.utf8.count }
  }

  /// What VoiceOver reads after the row's other facts.
  var accessibilityParts: [String] {
    var parts: [String] = []
    if idle {
      parts.append("idle")
    }
    switch unseen {
    case .activity: parts.append("new activity")
    case .needsYou: parts.append("needs you, not seen")
    case nil: break
    }
    return parts
  }
}

private extension SessionSummary {
  var isNeedsYou: Bool {
    if case .needsYou = state {
      return true
    }
    return false
  }
}

/// The idle "zzz", drawn small and grey before the row's PR number or line counts.
struct IdleMark: View {
  var body: some View {
    Image(systemName: "zzz")
      .font(.system(size: 9, weight: .semibold))
      .foregroundStyle(.secondary)
      .accessibilityHidden(true)
  }
}

/// The unseen-activity dot at the row's trailing edge.
struct UnseenDot: View {
  let unseen: CheckoutActivity.Unseen

  var body: some View {
    Circle()
      .fill(unseen.color)
      .frame(width: 7, height: 7)
      .accessibilityHidden(true)
  }
}

extension Workspace {
  /// The marks for one checkout row, from the sessions this Mac's own paired host reports in that folder. Hosts on
  /// other Macs never speak for a local checkout.
  func checkoutActivity(_ path: String) -> CheckoutActivity {
    let sessions = localHosts.flatMap { host in
      CheckoutActivity.sessions(host.store.sessions.values, for: path, among: knownCheckouts)
    }
    return CheckoutActivity(sessions: sessions, seen: seen(path))
  }

  /// Every checkout and plain folder the sidebar can list on this Mac.
  var knownCheckouts: Set<String> {
    Set((local?.repos ?? []).flatMap { [$0.id] + ($0.worktrees ?? []).map(\.path) } + unlistedFolders)
  }
}
