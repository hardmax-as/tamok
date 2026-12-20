import Foundation

public extension MergedInbox {
  /// Keeps matching rows in their current group, worktree section and sort order.
  nonisolated func matchingGroups(_ groups: [InboxGroup], query: String) -> [InboxGroup] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else { return groups }
    return groups.compactMap { group in
      var result = group
      result.sections = group.sections.compactMap { section in
        var result = section
        result.sessions = section.sessions.filter { row in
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
