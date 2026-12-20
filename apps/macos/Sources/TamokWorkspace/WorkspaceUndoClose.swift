import Foundation
import Observation
import TamokClient
import TamokProtocol

/// A recently closed tab kept in memory so `⇧⌘T` (Reopen Closed Tab) can restore it immediately.
struct ClosedTabRecord: Identifiable, Equatable {
  let id = UUID()
  let pane: WorkspaceLayout.Pane
  let folder: String?
  let splitID: UUID?
  let closedAt: Date
  let localShellID: UUID?
}

/// Bounded Undo-Close history (`⇧⌘T`) with a 60-second attachment grace window so reopening a
/// local Tamok Rosta tab restores its live terminal without reconnecting.
@MainActor
@Observable
final class WorkspaceUndoCloseStore {
  static let maxHistory = 20
  static let defaultGraceDuration: Duration = .seconds(60)

  private(set) var history: [ClosedTabRecord] = []
  @ObservationIgnored private var cleanupTasks: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored var graceDuration: Duration = defaultGraceDuration

  var canReopen: Bool {
    !history.isEmpty
  }

  func isRetained(shellID: UUID) -> Bool {
    cleanupTasks[shellID] != nil
  }

  func record(
    _ pane: WorkspaceLayout.Pane,
    folder: String?,
    splitID: UUID?,
    localShellID: UUID?,
    now: Date = Date(),
    onExpire: @escaping @MainActor (UUID) -> Void
  ) {
    let record = ClosedTabRecord(
      pane: pane,
      folder: folder,
      splitID: splitID,
      closedAt: now,
      localShellID: localShellID
    )
    history.append(record)
    if history.count > Self.maxHistory {
      let dropped = history.removeFirst()
      if let droppedShellID = dropped.localShellID,
         !history.contains(where: { $0.localShellID == droppedShellID })
      {
        cancelGrace(for: droppedShellID)
        onExpire(droppedShellID)
      }
    }
    if let localShellID {
      scheduleGraceCleanup(for: localShellID, onExpire: onExpire)
    }
  }

  func popMostRecent() -> ClosedTabRecord? {
    guard let record = history.popLast() else { return nil }
    if let shellID = record.localShellID {
      cancelGrace(for: shellID)
    }
    return record
  }

  func cancelGrace(for shellID: UUID) {
    cleanupTasks.removeValue(forKey: shellID)?.cancel()
  }

  func cancelAll() {
    for task in cleanupTasks.values {
      task.cancel()
    }
    cleanupTasks.removeAll()
  }

  private func scheduleGraceCleanup(for shellID: UUID, onExpire: @escaping @MainActor (UUID) -> Void) {
    cleanupTasks[shellID]?.cancel()
    let delay = graceDuration
    cleanupTasks[shellID] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard let self, !Task.isCancelled else { return }
      cleanupTasks.removeValue(forKey: shellID)
      onExpire(shellID)
    }
  }
}

extension WorkspaceLayout {
  /// Closes every tab whose `id` is in `ids` inside the split containing `pivotID`, keeping `pivotID` selected.
  @discardableResult
  mutating func closeTabs(_ ids: Set<UUID>, keeping pivotID: UUID) -> Int {
    guard !ids.isEmpty,
          let position = splits.firstIndex(where: { $0.tabs.contains { $0.id == pivotID } })
    else { return 0 }
    let before = splits[position].tabs.count
    splits[position].tabs.removeAll { $0.id != pivotID && ids.contains($0.id) }
    if let keptIndex = splits[position].tabs.firstIndex(where: { $0.id == pivotID }) {
      splits[position].index = keptIndex
    }
    focusIndex = position
    return before - splits[position].tabs.count
  }
}

extension Workspace {
  var canReopenClosedTab: Bool {
    undoClose.canReopen
  }

  /// Records `pane` into the Undo Close stack and starts its 60 s grace window before closing its viewer.
  func recordClosedPane(_ pane: WorkspaceLayout.Pane, splitID: UUID?) {
    guard pane.key != nil else { return }
    let shellID = localShell(pane.key)?.id
    undoClose.record(pane, folder: folderContext, splitID: splitID, localShellID: shellID) { [weak self] expiredID in
      guard let self else { return }
      let key = Self.key(for: expiredID)
      if !isOpenAnywhere(key) {
        local?.closeAttachment(expiredID)
      }
    }
  }

  /// Reopens the most recently closed tab (`⇧⌘T`), switching back to its folder and reusing its live viewer.
  @discardableResult
  func reopenClosedTab() -> Bool {
    guard let record = undoClose.popMostRecent() else { return false }
    if let folder = record.folder {
      if contexts.path != folder {
        chooseFolder(folder)
      }
    } else if contexts.path != nil {
      showPairedReaders()
    }
    var next = layout
    next.restoreDetached(record.pane)
    layout = next
    return true
  }

  /// Closes every other tab in the split containing `paneID` (skipping tabs with active work to avoid silent loss).
  @discardableResult
  func closeOtherTabs(keeping paneID: UUID) -> Int {
    guard let split = layout.split(containing: paneID) else { return 0 }
    let candidates = split.tabs.filter { $0.id != paneID && !hasWork($0) }
    guard !candidates.isEmpty else { return 0 }
    for pane in candidates {
      recordClosedPane(pane, splitID: split.id)
    }
    var next = layout
    _ = next.closeTabs(Set(candidates.map(\.id)), keeping: paneID)
    layout = next
    return candidates.count
  }

  /// Closes tabs to the right of `paneID` in its split (skipping tabs with active work to avoid silent loss).
  @discardableResult
  func closeTabsToRight(of paneID: UUID) -> Int {
    guard let split = layout.split(containing: paneID),
          let pivot = split.tabs.firstIndex(where: { $0.id == paneID })
    else { return 0 }
    let trailing = split.tabs[(pivot + 1)...].filter { !hasWork($0) }
    guard !trailing.isEmpty else { return 0 }
    for pane in trailing {
      recordClosedPane(pane, splitID: split.id)
    }
    var next = layout
    _ = next.closeTabs(Set(trailing.map(\.id)), keeping: paneID)
    layout = next
    return trailing.count
  }

  /// Cycles focus to the next local tab or paired session currently in `.needsYou` state (`⌥⌘J`).
  @discardableResult
  func jumpToNextNeedsYou() -> Bool {
    var targets: [HostSessionKey] = []
    if let local {
      for shell in local.sessions where !local.hasEnded(shell) && !local.agentUnavailable(shell) {
        let key = Self.key(for: shell.id)
        let probePane = WorkspaceLayout.Pane(key: key)
        if effectiveSessionState(for: probePane)?.isNeedsYouState == true {
          targets.append(key)
        }
      }
    }
    for session in inbox.sessions where session.state.isNeedsYouState {
      if let key = HostSessionKey(session.id), !targets.contains(key) {
        targets.append(key)
      }
    }
    guard !targets.isEmpty else { return false }
    let nextTarget: HostSessionKey = if let current = selection, let index = targets.firstIndex(of: current) {
      targets[(index + 1) % targets.count]
    } else {
      targets[0]
    }
    select(nextTarget)
    return true
  }

  /// Jumps directly to the 1-based visible sidebar place (`⌃1`–`⌃9`, `⌃0` = 10th).
  @discardableResult
  func selectSidebarPlace(at oneBasedIndex: Int) -> Bool {
    let checkouts = sidebarCheckouts
    let zeroBased = oneBasedIndex - 1
    guard checkouts.indices.contains(zeroBased) else { return false }
    chooseFolder(checkouts[zeroBased].path)
    return true
  }

  /// Opens the focused folder in the user's preferred editor (`⌘O`).
  @discardableResult
  func openFocusedInPreferredEditor() -> Bool {
    guard let app = preferredOpenInApp,
          let folder = openInFolder,
          LocalRepositories.directoryExists(folder)
    else { return false }
    open(app, folder: folder)
    return true
  }

  func isOpenAnywhere(_ key: HostSessionKey) -> Bool {
    if isDetached(key) || contexts.paired.panes.contains(where: { $0.key == key }) {
      return true
    }
    return contexts.folders.values.contains { $0.panes.contains { $0.key == key } }
  }
}
