import Foundation
import TamokProtocol

/// Pure nested lead/worker ordering for session lists (TAM-246).
///
/// Nests child sessions immediately after their live parent only when `parentSessionId` is set and the parent
/// appears in the same visible list (and on the same host when ids are `HostSessionKey` strings). Orphaned
/// children stay at depth 0 in their original relative position, cycles are broken deterministically without
/// losing any row, and lists with no linked sessions return untouched in exact original order.
public nonisolated enum SessionHierarchy {
  public struct Entry: Identifiable, Equatable, Sendable {
    public var session: SessionSummary
    /// 0 for top-level sessions (including orphans), 1...maxDepth for nested children.
    public var depth: Int

    public var id: String {
      session.id
    }

    public init(session: SessionSummary, depth: Int) {
      self.session = session
      self.depth = depth
    }
  }

  /// Orders `sessions` so children appear immediately below their visible parent, capped at `maxDepth` (default 1).
  public static func order(_ sessions: [SessionSummary], maxDepth: Int = 1) -> [Entry] {
    guard sessions.contains(where: { $0.parentSessionId != nil }) else {
      return sessions.map { Entry(session: $0, depth: 0) }
    }
    let clampedMaxDepth = max(1, maxDepth)
    let visibleIDs = Set(sessions.map(\.id))
    var parentOf: [String: String] = [:]
    for session in sessions {
      if let parent = resolvedParentID(for: session, visibleIDs: visibleIDs) {
        parentOf[session.id] = parent
      }
    }
    // Break any cycle deterministically by promoting the first-ordered cycle member to a root.
    for session in sessions where parentOf[session.id] != nil {
      if reachesSelf(start: session.id, parentOf: parentOf) {
        parentOf[session.id] = nil
      }
    }
    var childrenByParent: [String: [SessionSummary]] = [:]
    var roots: [SessionSummary] = []
    for session in sessions {
      if let parent = parentOf[session.id] {
        childrenByParent[parent, default: []].append(session)
      } else {
        roots.append(session)
      }
    }
    var ordered: [Entry] = []
    ordered.reserveCapacity(sessions.count)
    var emitted: Set<String> = []

    func appendSubtree(_ session: SessionSummary, depth: Int) {
      guard emitted.insert(session.id).inserted else { return }
      ordered.append(Entry(session: session, depth: min(depth, clampedMaxDepth)))
      for child in childrenByParent[session.id] ?? [] {
        appendSubtree(child, depth: depth + 1)
      }
    }

    for root in roots {
      appendSubtree(root, depth: 0)
    }
    for session in sessions where !emitted.contains(session.id) {
      appendSubtree(session, depth: 0)
    }
    return ordered
  }

  /// Reorders every section in `groups` so child workers sit immediately below their visible parent.
  public static func grouped(_ groups: [InboxGroup], maxDepth: Int = 1) -> [InboxGroup] {
    groups.map { group in
      guard group.sections.contains(where: { $0.sessions.contains(where: { $0.parentSessionId != nil }) }) else {
        return group
      }
      var copy = group
      copy.sections = group.sections.map { section in
        var updated = section
        updated.sessions = order(section.sessions, maxDepth: maxDepth).map(\.session)
        return updated
      }
      return copy
    }
  }

  /// Resolves `session.parentSessionId` within `visibleIDs`, scoping to the same host when ids are `HostSessionKey`s.
  public static func resolvedParentID(for session: SessionSummary, visibleIDs: Set<String>) -> String? {
    guard let rawParent = session.parentSessionId, !rawParent.isEmpty else { return nil }
    if let key = HostSessionKey(session.id) {
      let candidate = HostSessionKey(hostId: key.hostId, sessionId: rawParent).text
      return candidate != session.id && visibleIDs.contains(candidate) ? candidate : nil
    }
    return rawParent != session.id && visibleIDs.contains(rawParent) ? rawParent : nil
  }

  private static func reachesSelf(start: String, parentOf: [String: String]) -> Bool {
    var cursor = parentOf[start]
    var visited: Set<String> = []
    while let current = cursor {
      if current == start {
        return true
      }
      if !visited.insert(current).inserted {
        return false
      }
      cursor = parentOf[current]
    }
    return false
  }
}
