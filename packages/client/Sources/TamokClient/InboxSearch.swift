import Foundation
import TamokProtocol

public extension MergedInbox {
  /// Keeps matching rows in their current group, worktree section and sort order. `activeOnly` (the inbox's Active
  /// filter) keeps only rows for which `isActive` holds: live activity by default, or the activity a scroll began with
  /// (`InboxScrollOrder.wasActive`). Groups and sections left without rows, idle entry points included, drop out.
  nonisolated func matchingGroups(
    _ groups: [InboxGroup], query: String, activeOnly: Bool = false,
    isActive: (SessionSummary) -> Bool = InboxActivity.isActive
  ) -> [InboxGroup] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty || activeOnly else { return groups }
    return groups.compactMap { group in
      var result = group
      result.sections = group.sections.compactMap { section in
        var result = section
        result.sessions = section.sessions.filter { row in
          if activeOnly, !isActive(row) {
            return false
          }
          if term.isEmpty {
            return true
          }
          let session = origin(of: row.id)?.session ?? row
          let repoName = FolderLayout.repoID(of: row).flatMap { repoOrigins[$0]?.repo.name }
          return [session.title, repoName, session.repoRoot, session.cwd].contains {
            $0?.localizedStandardContains(term) == true
          }
        }
        return result.sessions.isEmpty ? nil : result
      }
      return result.sections.isEmpty ? nil : result
    }
  }
}
