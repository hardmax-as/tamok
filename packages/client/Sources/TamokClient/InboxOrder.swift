import TamokProtocol

/// Inbox ordering from docs/PLAN.md phase 1: Needs you → Failed → Working → Done → Idle → Unknown,
/// most recently active first within a group (the host's last activity, else `updatedAt`).
public nonisolated enum InboxOrder {
  public static func rank(_ state: SessionState) -> Int {
    switch state {
    case .needsYou: 0
    case .failed: 1
    case .working: 2
    case .done: 3
    case .idle: 4
    case .unknown: 5
    }
  }

  public static func sorted(_ sessions: [SessionSummary]) -> [SessionSummary] {
    sessions.sorted { lhs, rhs in
      let (left, right) = (rank(lhs.state), rank(rhs.state))
      if left != right {
        return left < right
      }
      let (leftTime, rightTime) = (ActivityTimeFormat.lastActivity(of: lhs), ActivityTimeFormat.lastActivity(of: rhs))
      if leftTime != rightTime {
        return leftTime > rightTime
      }
      return lhs.id < rhs.id
    }
  }
}
