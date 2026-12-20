import Foundation
import TamokProtocol

/// The session's subagent list, with older finished work available behind a disclosure.
public nonisolated struct SubagentList {
  public enum Header: Equatable, Sendable { case active, quiet, hidden }
  public let header: Header
  public let visible: [SubagentSummary]
  public let olderFinished: [SubagentSummary]

  public var all: [SubagentSummary] {
    visible + olderFinished
  }

  public init(_ subagents: [SubagentSummary], now: Date) {
    let ordered = subagents.sorted(by: Self.precedes)
    olderFinished = ordered.filter { Self.isHistory($0, now: now) }
    visible = ordered.filter { !Self.isHistory($0, now: now) }
    if subagents.isEmpty || subagents.allSatisfy({
      ($0.status == .done || $0.status == .failed) && Self.older($0, than: 2 * 3600, now: now)
    }) {
      header = .hidden
    } else if visible.contains(where: { $0.status == .running || $0.status == .failed }) {
      header = .active
    } else {
      header = .quiet
    }
  }

  private static func isHistory(_ subagent: SubagentSummary, now: Date) -> Bool {
    switch subagent.status {
    case .done: older(subagent, than: 30 * 60, now: now)
    case .failed: older(subagent, than: 2 * 3600, now: now)
    default: false
    }
  }

  /// Last activity is the existing protocol's age signal. Start time does not prove when a run finished.
  private static func older(_ subagent: SubagentSummary, than interval: TimeInterval, now: Date) -> Bool {
    guard let last = subagent.lastActivityAt else { return false }
    return now.timeIntervalSince(last) > interval
  }

  private static func precedes(_ lhs: SubagentSummary, _ rhs: SubagentSummary) -> Bool {
    func rank(_ status: SubagentSummary.Status) -> Int {
      switch status {
      case .running: 0
      case .failed: 1
      default: 2
      }
    }
    let leftRank = rank(lhs.status), rightRank = rank(rhs.status)
    if leftRank != rightRank {
      return leftRank < rightRank
    }
    let left = lhs.lastActivityAt ?? lhs.startedAt ?? .distantPast
    let right = rhs.lastActivityAt ?? rhs.startedAt ?? .distantPast
    return left == right ? lhs.id < rhs.id : left > right
  }
}
