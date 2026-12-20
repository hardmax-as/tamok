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
  public static func isActive(_ session: SessionSummary) -> Bool {
    switch session.state {
    case .working, .needsYou: true
    case .idle, .done, .unknown: session.hasActiveSubagents
    case .failed: false
    }
  }

  /// Every active session in `sessions`, parked and snoozed ones included.
  public static func count(in sessions: [SessionSummary]) -> Int {
    sessions.count(where: isActive)
  }
}
