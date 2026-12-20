import Foundation
import TamokProtocol

/// What a hook event does to a session's live activity line (TAM-16).
public enum HookActivity: Equatable, Sendable {
  /// Leave the current line (PostToolUse: the last tool stays while the agent thinks).
  case keep
  /// A new line from PreToolUse ("$ pnpm test").
  case set(String)
  /// A turn ended or started: drop the line.
  case clear
}

/// The row's activity line, strongest signal first. Pure, so the rules are tested directly.
///
/// - Needs you: "awaiting permission · <prompt summary>" or "awaiting answer · <question>" when the host
///   holds the prompt, plain "awaiting permission"/"awaiting answer" when only a hook said so; nothing for
///   plain input (the preview already shows the last message).
/// - Working: the hook's line (PreToolUse), else the adapter's (transcript tail, then the screen's status
///   line).
/// - Anything else: no line.
public enum InboxRowComposer {
  public static func activityLine(
    state: SessionState,
    pending: PermissionRequest?,
    hookLine: String?,
    adapterLine: String?
  ) -> String? {
    switch state {
    case let .needsYou(reason):
      let prefix: String
      switch pending?.kind {
      case .question?: prefix = "awaiting answer"
      case .toolUse?: prefix = "awaiting permission"
      case nil:
        switch reason {
        case .permission: prefix = "awaiting permission"
        case .question: prefix = "awaiting answer"
        case .input: return nil
        }
      }
      let summary = pending?.summary.oneLine(limit: WireLimits.maxActivityCharacters) ?? ""
      return ActivityLine.cap(summary.isEmpty ? prefix : "\(prefix) · \(summary)")
    case .working:
      return (hookLine ?? adapterLine).map(ActivityLine.cap)
    case .idle, .done, .failed, .unknown:
      return nil
    }
  }
}

extension SessionRegistry {
  /// Fills each session's `inboxRow`: the composed activity line and the cached PR badge. Last activity
  /// comes from the adapter and is kept as it is.
  func decorateRows(_ sessions: inout [String: SessionSummary], hookLines: [String: String]) {
    for (id, session) in sessions {
      var row = session.inboxRow ?? InboxRow()
      row.activityLine = InboxRowComposer.activityLine(
        state: session.state,
        pending: session.pendingPermission,
        hookLine: hookLines[id],
        adapterLine: session.inboxRow?.activityLine
      )
      if !session.isStoredPiHistory, let pullRequests = pullRequestProvider, let cwd = session.cwd {
        row.pullRequest = pullRequests.badge(cwd: cwd, branch: session.branch)
      }
      sessions[id] = session.withInboxRow(row)
    }
  }
}
