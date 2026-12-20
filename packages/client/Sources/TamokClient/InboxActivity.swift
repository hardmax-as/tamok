import Foundation
import TamokProtocol

/// Which inbox sessions count as active right now, for the iPhone inbox's "Active" filter and its count.
///
/// Tamok Workspace's sidebar filter works on folders and worktrees, where "Active" means a running agent or a live
/// terminal. Every session a host lists is a live terminal, so the session-level meaning is the one the host and
/// the close sheet already use (working or waiting for the user), plus the sidebar's subagent rule
/// (`Workspace.subagentsKeepWorking`): a session whose main agent merely stopped stays active while its subagents
/// work. A failure stays a failure.
public nonisolated enum InboxActivity {
  /// Working or waiting for the user.
  public static func isActive(_ state: SessionState) -> Bool {
    switch state {
    case .working, .needsYou: true
    case .idle, .done, .failed, .unknown: false
    }
  }

  public static func isActive(_ session: SessionSummary) -> Bool {
    isActive(session.state) || (session.state != .failed && session.hasActiveSubagents)
  }

  /// Every active session in `sessions`, parked and snoozed ones included.
  public static func count(in sessions: [SessionSummary]) -> Int {
    sessions.count { isActive($0) }
  }
}
