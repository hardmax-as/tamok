import Foundation
import TamokProtocol

/// A few first prompts for the Start sheet, from the place the user chose. Tapping one only fills the empty brief;
/// nothing starts until the user taps Start.
public enum StartSuggestions {
  public static func make(repo: RepoEntry, path: String, newWorktree: Bool, branch: String) -> [String] {
    var suggestions: [String] = []
    let newBranch = branch.trimmingCharacters(in: .whitespaces)
    if newWorktree, !newBranch.isEmpty {
      suggestions.append("Work on \(newBranch): first read the code it touches and propose a short plan.")
    } else if let current = repo.worktrees?.first(where: { $0.path == path }), let name = current.branch,
              !current.isMain, !WorktreeNames.isDefault(name)
    {
      suggestions.append("Review the changes on \(name) against the default branch and list what is left.")
    }
    if repo.kind == .git {
      suggestions.append("Run the tests, fix what fails and explain each fix.")
    }
    suggestions.append("Read this folder and suggest the next three tasks, smallest first.")
    return suggestions
  }
}

/// Branch names treated as the default branch, as the host does.
enum WorktreeNames {
  static func isDefault(_ name: String) -> Bool {
    ["main", "master"].contains(name)
  }
}
