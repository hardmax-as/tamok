import Foundation
import Observation
import SwiftUI

/// The user's pins and order for top-level sidebar places (repositories and folders), by path.
/// Places the user never moved keep the catalog's alphabetical order after the ones they did.
struct SidebarOrder: Codable, Equatable {
  private(set) var pinned: [String] = []
  private(set) var order: [String] = []

  static let key = "local.sidebarOrder"
  static let limit = 512

  init() {}

  init(defaults: UserDefaults) {
    guard let data = defaults.data(forKey: Self.key), data.count <= 256 * 1024,
          let saved = try? JSONDecoder().decode(Self.self, from: data) else { return }
    pinned = Self.unique(saved.pinned)
    order = Self.unique(saved.order)
  }

  func save(to defaults: UserDefaults) {
    defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
  }

  func isPinned(_ path: String) -> Bool {
    pinned.contains(path)
  }

  /// Splits `places` (in catalog order) into the pinned section and the rest, each in the user's order.
  func arrange(_ places: [String]) -> (pinned: [String], others: [String]) {
    let present = Set(places)
    let top = pinned.filter(present.contains)
    let rest = places.filter { !pinned.contains($0) }
    let ranked = order.filter { present.contains($0) && !pinned.contains($0) }
    let unranked = rest.filter { !order.contains($0) }
    return (top, ranked + unranked)
  }

  mutating func togglePin(_ path: String) {
    if let index = pinned.firstIndex(of: path) {
      pinned.remove(at: index)
    } else {
      pinned.append(path)
    }
    trim()
  }

  /// Removes a hidden place from pinned and custom order lists without affecting any other places.
  mutating func remove(_ path: String) {
    pinned.removeAll { $0 == path }
    order.removeAll { $0 == path }
  }

  /// Applies a drag within one section. `visible` is that section as shown, so places that are
  /// currently missing keep their saved rank.
  mutating func move(_ source: IndexSet, to destination: Int, in visible: [String], pinnedSection: Bool) {
    var moved = visible
    moved.move(fromOffsets: source, toOffset: destination)
    if pinnedSection {
      pinned = Self.merge(moved, into: pinned)
    } else {
      order = Self.merge(moved, into: order.isEmpty ? visible : order)
    }
    trim()
  }

  /// Moves one place up (-1) or down (+1) within its section, for the keyboard and VoiceOver.
  mutating func step(_ path: String, by offset: Int, in visible: [String], pinnedSection: Bool) {
    guard let index = visible.firstIndex(of: path) else { return }
    let target = index + offset
    guard visible.indices.contains(target) else { return }
    move(IndexSet(integer: index), to: offset > 0 ? target + 1 : target, in: visible, pinnedSection: pinnedSection)
  }

  /// Moves `dragged` to `target`'s position within `visible` for drag-and-drop reordering.
  /// Moving down places `dragged` after `target`; moving up places `dragged` before `target`.
  /// Refuses same-item drops, unknown paths, and cross-section drops without mutating order.
  @discardableResult
  mutating func reorder(_ dragged: String, to target: String, in visible: [String], pinnedSection: Bool) -> Bool {
    guard dragged != target,
          isPinned(dragged) == pinnedSection,
          isPinned(target) == pinnedSection,
          let from = visible.firstIndex(of: dragged),
          let to = visible.firstIndex(of: target)
    else { return false }
    let destination = from < to ? to + 1 : to
    move(IndexSet(integer: from), to: destination, in: visible, pinnedSection: pinnedSection)
    return true
  }

  /// Rewrites the visible places' relative order and keeps hidden saved places in their slots.
  private static func merge(_ visible: [String], into saved: [String]) -> [String] {
    let shown = Set(visible)
    var queue = visible.makeIterator()
    var result = saved.map { shown.contains($0) ? queue.next() ?? $0 : $0 }
    while let next = queue.next() {
      result.append(next)
    }
    return unique(result)
  }

  private static func unique(_ paths: [String]) -> [String] {
    var seen = Set<String>()
    return paths.filter { $0.hasPrefix("/") && seen.insert($0).inserted }.suffix(limit).map(\.self)
  }

  private mutating func trim() {
    pinned = Self.unique(pinned)
    order = Self.unique(order)
  }
}

/// Observable owner of the saved order, so every sidebar row updates after a pin or a move.
@Observable
final class SidebarPlaces {
  private let defaults: UserDefaults
  private(set) var order: SidebarOrder

  init(defaults: UserDefaults) {
    self.defaults = defaults
    order = SidebarOrder(defaults: defaults)
  }

  func update(_ change: (inout SidebarOrder) -> Void) {
    var next = order
    change(&next)
    guard next != order else { return }
    order = next
    next.save(to: defaults)
  }

  @discardableResult
  func reorder(_ dragged: String, to target: String, in visible: [String], pinnedSection: Bool) -> Bool {
    var changed = false
    update { changed = $0.reorder(dragged, to: target, in: visible, pinnedSection: pinnedSection) }
    return changed
  }
}

extension Workspace {
  /// Top-level places in catalog order: folders without a catalog entry first, then repositories.
  var sidebarPlaces: [String] {
    unlistedFolders + (local?.repos.map(\.id) ?? [])
  }

  /// The places in the order the sidebar lists them: pinned first, then each group's places in the host's order
  /// (TAM-186), then the places in no group. Menus and keyboard navigation walk this same order.
  var arrangedPlaces: (pinned: [String], others: [String]) {
    let arranged: (pinned: [String], others: [String]) = local?.places.order.arrange(sidebarPlaces) ?? ([], [])
    let grouping = placeGrouping(arranged.others)
    return (arranged.pinned, grouping.groups.flatMap(\.places) + grouping.ungrouped)
  }

  /// The sidebar section that lists `path`: Pinned, the place's group, or the places in no group.
  func placeSection(holding path: String) -> (places: [String], pinned: Bool)? {
    let arranged = arrangedPlaces
    if arranged.pinned.contains(path) {
      return (arranged.pinned, true)
    }
    let grouping = placeGrouping(arranged.others)
    let places = grouping.groups.first { $0.places.contains(path) }?.places ?? grouping.ungrouped
    return places.contains(path) ? (places, false) : nil
  }

  /// The repository or folder that holds the checkout open in the main area.
  var selectedPlace: String? {
    guard let path = folderContext, let local else { return nil }
    let place = local.repository(forCheckout: path)?.id ?? path
    return sidebarPlaces.contains(place) ? place : nil
  }

  var selectedPlaceIsPinned: Bool {
    selectedPlace.map { local?.places.order.isPinned($0) == true } ?? false
  }

  func togglePin(_ path: String? = nil) {
    guard let path = path ?? selectedPlace else { return }
    local?.places.update { $0.togglePin(path) }
  }

  /// Moves a place one step within the section the sidebar shows it in. Returns false at either end.
  @discardableResult
  func movePlace(_ path: String? = nil, by offset: Int) -> Bool {
    guard let path = path ?? selectedPlace, let local, canMovePlace(path, by: offset),
          let section = placeSection(holding: path) else { return false }
    local.places.update { $0.step(path, by: offset, in: section.places, pinnedSection: section.pinned) }
    return true
  }

  func canMovePlace(_ path: String? = nil, by offset: Int) -> Bool {
    guard let path = path ?? selectedPlace, let section = placeSection(holding: path)?.places else { return false }
    return section.firstIndex(of: path).map { section.indices.contains($0 + offset) } ?? false
  }
}

/// Context menu for a top-level place.
struct PlaceActions: View {
  let workspace: Workspace
  let path: String
  let pinned: Bool

  var body: some View {
    Button(pinned ? "Unpin" : "Pin to Top", systemImage: pinned ? "pin.slash" : "pin") { workspace.togglePin(path) }
    Divider()
    Button("Move Up", systemImage: "arrow.up") { workspace.movePlace(path, by: -1) }
      .disabled(!workspace.canMovePlace(path, by: -1))
    Button("Move Down", systemImage: "arrow.down") { workspace.movePlace(path, by: 1) }
      .disabled(!workspace.canMovePlace(path, by: 1))
  }
}

/// Native context menu for a repository worktree row in the sidebar.
struct WorktreeContextMenu: View {
  let workspace: Workspace
  let local: LocalWorkspace
  let row: WorktreeRow
  let repoRoot: String
  let repoName: String
  let onHandOff: (SessionHandoffSheetTarget) -> Void

  var body: some View {
    Button("New Terminal", systemImage: "terminal") {
      workspace.newTerminal(in: row.path)
    }
    .accessibilityIdentifier("worktree-new-terminal-action")
    if let notifications = workspace.notifications {
      WorkspaceScopeNotificationMenu(
        title: "Notifications",
        inheritLabel: "Inherit (from \(repoName))",
        current: notifications.settings.explicitWorktreeRule(for: row.path)
      ) { mode in
        notifications.setWorktreeRule(mode, for: row.path)
      }
    }
    if let loaded = workspace.repoScripts.loadedConfig(for: repoRoot), loaded.config.hasAnyRunnableScript {
      Menu("Run Script (tamok.json)", systemImage: "play") {
        if loaded.config.cleaned(loaded.config.run) != nil {
          Button("Run (⌘R)") {
            workspace.repoScripts.request(.run, in: row.path, repoRoot: repoRoot, workspace: workspace)
          }
        }
        if loaded.config.cleaned(loaded.config.setup) != nil {
          Button("Setup") {
            workspace.repoScripts.request(.setup, in: row.path, repoRoot: repoRoot, workspace: workspace)
          }
        }
        ForEach(loaded.config.namedScripts, id: \.name) { item in
          Button(item.name) {
            workspace.repoScripts.request(.named(item.name), in: row.path, repoRoot: repoRoot, workspace: workspace)
          }
        }
      }
    }
    Divider()
    if let preferred = workspace.openIn.preferred(using: local.defaults), preferred.id != "finder" {
      Button("Open in \(preferred.name)", systemImage: "arrow.up.forward.app") {
        open(preferred)
      }
      .accessibilityIdentifier("worktree-open-editor-action")
    }
    let apps = workspace.openIn.apps
    if !apps.isEmpty {
      Menu("Open in…", systemImage: "square.and.arrow.up") {
        ForEach(apps) { app in
          if app.id == "finder", apps.count > 1 {
            Divider()
          }
          Button(app.name) {
            open(app)
          }
        }
      }
    }
    Button("Reveal in Finder", systemImage: "folder") {
      NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: row.path)])
    }
    .accessibilityIdentifier("worktree-reveal-finder-action")
    Button("Copy Path", systemImage: "doc.on.doc") {
      copyToPasteboard(row.path)
    }
    .accessibilityIdentifier("worktree-copy-path-action")
    if let branch = row.branch, !branch.isEmpty {
      Button("Copy Branch Name", systemImage: "arrow.triangle.branch") {
        copyToPasteboard(branch)
      }
      .accessibilityIdentifier("worktree-copy-branch-action")
    }
    if workspace.canHandOff(worktreePath: row.path) {
      Divider()
      Button {
        if let coordinator = workspace.makeHandoffCoordinator(
          forWorktreePath: row.path, repoName: repoName, branch: row.branch
        ) {
          onHandOff(SessionHandoffSheetTarget(coordinator: coordinator))
        }
      } label: {
        Label("Hand Off to Another Host…", systemImage: "arrow.left.arrow.right")
      }
      .accessibilityIdentifier("worktree-handoff-action")
    }
    if !row.isDefault {
      Divider()
      let isPinned = workspace.worktreeArchive.isPinned(row.path)
      Button(isPinned ? "Unpin Worktree" : "Pin Worktree", systemImage: isPinned ? "pin.slash" : "pin") {
        workspace.worktreeArchive.togglePin(row.path)
      }
      .accessibilityIdentifier("worktree-pin-action")
      let isArchived = workspace.worktreeArchive.isArchived(row.path)
      Button(
        isArchived ? "Unarchive Worktree" : "Archive Worktree",
        systemImage: isArchived ? "tray.and.arrow.up" : "archivebox"
      ) {
        if isArchived {
          workspace.worktreeArchive.unarchive(row.path)
        } else {
          workspace.worktreeArchive.archive(row.path)
        }
      }
      .accessibilityIdentifier("worktree-archive-action")
      Button("Manage & Delete Worktrees…", systemImage: "trash", role: .destructive) {
        WorktreeCleanupPresenter.present(for: workspace)
      }
      .accessibilityIdentifier("worktree-delete-action")
    }
  }

  private func open(_ app: OpenInApp) {
    app.open(row.path, defaults: local.defaults) { folder in
      workspace.newTerminal(in: folder, script: OpenInApp.editorScript)
    }
  }

  private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
