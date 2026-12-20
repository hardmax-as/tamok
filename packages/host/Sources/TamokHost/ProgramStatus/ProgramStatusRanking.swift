import Foundation
import TamokProtocol

extension SessionSummary {
  /// A terminal's OSC 7501 summary, ranked as docs/ARCHITECTURE.md orders the signals: above state files
  /// and screen heuristics (whatever their age, because the agent itself reports it), below hooks. Hooks are
  /// applied later, in `SessionRegistry.recompute`, where a hook at or after `updatedAt` wins; so the ranked
  /// state carries the report's transition time even when the rollout has received later writes.
  ///
  /// A screen-parsed dialog stays only while the report also says the agent waits: it is then how the user
  /// answers. The record's message becomes the row's activity line while someone must act, or while the agent
  /// works and nothing better is known.
  mutating func applyProgramStatus(_ status: ProgramStatusSummary) {
    state = status.state
    statusSource = .programStatus
    updatedAt = status.changedAt
    var waits = false
    if case .needsYou = status.state {
      waits = true
    }
    if !waits, let prompt = pendingPermission,
       prompt.tool == ScreenDialog.toolName || prompt.id.hasPrefix("screen-")
    {
      pendingPermission = nil
      capabilities.remove(.answerPermission)
    }
    guard let activity = status.activity else { return }
    var row = inboxRow ?? InboxRow()
    if waits || (status.state == .working && row.activityLine == nil) {
      row.activityLine = activity
    }
    inboxRow = row.isEmpty ? nil : row
  }
}
