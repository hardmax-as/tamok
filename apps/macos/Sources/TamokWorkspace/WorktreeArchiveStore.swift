import Foundation
import Observation
import SwiftUI
import TamokProtocol

/// Persists reversible archived (hidden-without-deleting) non-main worktrees and individual pinned worktrees
/// in `UserDefaults`. Archiving hides a finished worktree from the sidebar without touching disk or Git branches.
@MainActor
@Observable
final class WorktreeArchiveStore {
  static let archivedStorageKey = "workspace.archivedWorktrees"
  static let pinnedStorageKey = "workspace.pinnedWorktrees"

  private let defaults: UserDefaults
  private(set) var archivedPaths: Set<String>
  private(set) var pinnedPaths: Set<String>

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let savedArchived = defaults.stringArray(forKey: Self.archivedStorageKey) ?? []
    archivedPaths = Set(savedArchived.map(LocalWorkspace.normalizedSidebarPath))
    let savedPinned = defaults.stringArray(forKey: Self.pinnedStorageKey) ?? []
    pinnedPaths = Set(savedPinned.map(LocalWorkspace.normalizedSidebarPath))
  }

  func isArchived(_ path: String) -> Bool {
    archivedPaths.contains(LocalWorkspace.normalizedSidebarPath(path))
  }

  func isPinned(_ path: String) -> Bool {
    pinnedPaths.contains(LocalWorkspace.normalizedSidebarPath(path))
  }

  func archive(_ path: String) {
    let normalized = LocalWorkspace.normalizedSidebarPath(path)
    pinnedPaths.remove(normalized)
    archivedPaths.insert(normalized)
    save()
  }

  func unarchive(_ path: String) {
    let normalized = LocalWorkspace.normalizedSidebarPath(path)
    guard archivedPaths.remove(normalized) != nil else { return }
    save()
  }

  func togglePin(_ path: String) {
    let normalized = LocalWorkspace.normalizedSidebarPath(path)
    if pinnedPaths.remove(normalized) == nil {
      archivedPaths.remove(normalized)
      pinnedPaths.insert(normalized)
    }
    save()
  }

  func archivedWorktrees(in repo: RepoEntry) -> [WorktreeEntry] {
    (repo.worktrees ?? []).filter { !$0.isMain && isArchived($0.path) }
  }

  /// Non-archived worktrees ordered with the main checkout first, then pinned worktrees, then the rest.
  func orderedActiveWorktrees(from trees: [WorktreeEntry]) -> [WorktreeEntry] {
    let active = trees.filter { $0.isMain || !isArchived($0.path) }
    let main = active.filter(\.isMain)
    let pinned = active.filter { !$0.isMain && isPinned($0.path) }
    let unpinned = active.filter { !$0.isMain && !isPinned($0.path) }
    return main + pinned + unpinned
  }

  func prune(keeping existingPaths: Set<String>) {
    let normalizedExisting = Set(existingPaths.map(LocalWorkspace.normalizedSidebarPath))
    let nextArchived = archivedPaths.intersection(normalizedExisting)
    let nextPinned = pinnedPaths.intersection(normalizedExisting)
    guard nextArchived != archivedPaths || nextPinned != pinnedPaths else { return }
    archivedPaths = nextArchived
    pinnedPaths = nextPinned
    save()
  }

  private func save() {
    defaults.set(archivedPaths.sorted(), forKey: Self.archivedStorageKey)
    defaults.set(pinnedPaths.sorted(), forKey: Self.pinnedStorageKey)
  }
}

struct ArchivedWorktreesSection<RowContent: View>: View {
  let repoID: String
  let archivedTrees: [WorktreeEntry]
  @ViewBuilder let rowContent: (WorktreeRow) -> RowContent
  @State private var showing = false

  var body: some View {
    let rows = WorktreeGrouping.groups(archivedTrees).flatMap(\.rows)
    VStack(alignment: .leading, spacing: 2) {
      Button {
        showing.toggle()
      } label: {
        HStack(spacing: 5) {
          Image(systemName: showing ? "chevron.down" : "chevron.right")
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(.tertiary)
            .frame(width: 12, height: 16)
          Image(systemName: "archivebox")
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
          Text(verbatim: "Archived (\(archivedTrees.count))")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer(minLength: 0)
        }
        .padding(.leading, 12)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("local.archivedWorktrees." + repoID)
      if showing {
        ForEach(rows) { row in
          rowContent(row)
            .opacity(0.75)
            .padding(.leading, 4)
        }
      }
    }
  }
}
