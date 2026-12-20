import Foundation
import Observation

/// Flattened visible row for SwiftUI's lazy files tree (TAM-240).
nonisolated struct VisibleFileRow: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case entry(WorktreeFileEntry)
    case truncated(parent: String, remaining: Int)
  }

  let id: String
  let depth: Int
  let kind: Kind
}

/// Lazy expandable file tree state for the selected local worktree.
@Observable
final class WorktreeFileTree {
  private(set) var root: String?
  private(set) var gitStatus = GitWorktreeStatus.empty
  private(set) var pages: [String: WorktreeDirectoryPage] = [:]
  private(set) var expanded: Set<String> = []
  private(set) var selectedPath: String?
  private(set) var preview: WorktreeFilePreview?
  private(set) var loading = false
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private let maxEntries: Int

  init(maxEntries: Int = WorktreeDirectoryReader.defaultMaxEntries) {
    self.maxEntries = maxEntries
  }

  /// Flattens expanded folders into a single array for `LazyVStack` rendering.
  var visibleRows: [VisibleFileRow] {
    var rows: [VisibleFileRow] = []
    appendVisible(parent: "", depth: 0, into: &rows)
    return rows
  }

  func load(root newRoot: String?, force: Bool = false) async {
    guard let newRoot, LocalRepositories.directoryExists(newRoot) else {
      reset()
      return
    }
    let canonical = WorktreeDirectoryReader.strictRealpath(newRoot) ?? newRoot
    if !force, root == canonical, pages[""] != nil {
      return
    }
    generation += 1
    let started = generation
    if root != canonical {
      root = canonical
      expanded = []
      selectedPath = nil
      preview = nil
      pages = [:]
    }
    loading = true
    let status = await WorktreeDirectoryReader.gitStatus(root: canonical)
    let rootPage = await WorktreeDirectoryReader.list(
      relativePath: "", root: canonical, status: status, maxEntries: maxEntries
    )
    guard generation == started else { return }
    gitStatus = status
    var refreshed: [String: WorktreeDirectoryPage] = ["": rootPage]
    for folder in expanded.sorted() {
      let page = await WorktreeDirectoryReader.list(
        relativePath: folder, root: canonical, status: status, maxEntries: maxEntries
      )
      guard generation == started else { return }
      refreshed[folder] = page
    }
    pages = refreshed
    loading = false
    if let selectedPath, preview != nil {
      await openPreview(relativePath: selectedPath)
    }
  }

  func toggleExpanded(_ entry: WorktreeFileEntry) async {
    guard entry.canExpand, let root else { return }
    if expanded.contains(entry.relativePath) {
      expanded.remove(entry.relativePath)
      return
    }
    expanded.insert(entry.relativePath)
    if pages[entry.relativePath] != nil {
      return
    }
    let started = generation
    let page = await WorktreeDirectoryReader.list(
      relativePath: entry.relativePath, root: root, status: gitStatus, maxEntries: maxEntries
    )
    guard generation == started else { return }
    pages[entry.relativePath] = page
  }

  func select(_ relativePath: String?) {
    selectedPath = relativePath
    if relativePath == nil {
      preview = nil
    }
  }

  func openPreview(relativePath: String) async {
    guard let root else { return }
    selectedPath = relativePath
    let started = generation
    let result = await WorktreeFilePreview.read(relativePath: relativePath, root: root)
    guard generation == started, selectedPath == relativePath else { return }
    preview = result
  }

  func closePreview() {
    preview = nil
  }

  func reset() {
    generation += 1
    root = nil
    gitStatus = .empty
    pages = [:]
    expanded = []
    selectedPath = nil
    preview = nil
    loading = false
  }

  private func appendVisible(parent: String, depth: Int, into rows: inout [VisibleFileRow]) {
    guard let page = pages[parent] else { return }
    for entry in page.entries {
      rows.append(VisibleFileRow(id: entry.relativePath, depth: depth, kind: .entry(entry)))
      if entry.canExpand, expanded.contains(entry.relativePath) {
        appendVisible(parent: entry.relativePath, depth: depth + 1, into: &rows)
      }
    }
    if page.truncatedCount > 0 {
      rows.append(VisibleFileRow(
        id: "truncated:\(parent)", depth: depth,
        kind: .truncated(parent: parent, remaining: page.truncatedCount)
      ))
    }
  }
}
