import AppKit
import Foundation
import SwiftUI
import TamokClient

/// Captures a weak reference to an `NSView` inside a tab bar so tear-off drag completion can read the
/// live window and tab-bar screen frames on demand without geometry polling.
final class TabBarWindowAnchorBox {
  weak var view: NSView?

  var frames: (window: CGRect, tabBar: CGRect)? {
    guard let view, let window = view.window else { return nil }
    let inWindow = view.convert(view.bounds, to: nil)
    return (window.frame, window.convertToScreen(inWindow))
  }
}

struct TabBarWindowAnchor: NSViewRepresentable {
  let box: TabBarWindowAnchorBox

  func makeNSView(context _: Context) -> NSView {
    let view = NSView()
    box.view = view
    return view
  }

  func updateNSView(_ view: NSView, context _: Context) {
    box.view = view
  }
}

/// One tab popped out of the main Workspace window into its own native window.
/// Keeps the original `WorkspaceLayout.Pane` and folder/paired context so returning it
/// docks the exact live terminal back into its home folder without reconnecting.
struct DetachedTab: Identifiable, Equatable {
  /// Stable window scene value matching `pane.id`.
  let id: UUID
  let pane: WorkspaceLayout.Pane
  /// Home folder path, or `nil` for a paired-host reader tab.
  let folder: String?
  /// Optional AppKit screen point from a tear-off drag, used once to position the new window.
  var initialScreenPoint: CGPoint?
}

/// Pure geometry rule deciding when a tab drag that was not dropped onto any tab bar should
/// tear off into a new window. Coordinates are in AppKit screen space (origin bottom-left, +Y up).
nonisolated enum TabTearOffGeometry {
  /// Vertical distance below the tab bar that counts as an intentional tear-off inside a maximized window.
  static let verticalTearOffDistance: CGFloat = 96

  static func shouldDetach(
    dropScreenPoint: CGPoint,
    sourceWindowFrame: CGRect,
    tabBarScreenFrame: CGRect?,
    acceptedInsideApp: Bool
  ) -> Bool {
    guard !acceptedInsideApp else { return false }
    if !sourceWindowFrame.contains(dropScreenPoint) {
      return true
    }
    if let tabBar = tabBarScreenFrame {
      return dropScreenPoint.y < tabBar.minY - verticalTearOffDistance
    }
    return false
  }

  /// Computes a clamped top-left window frame centered horizontally under `screenPoint`.
  static func windowFrame(
    size: CGSize,
    centeredUnder screenPoint: CGPoint,
    visibleScreenFrame: CGRect
  ) -> CGRect {
    let width = min(size.width, visibleScreenFrame.width)
    let height = min(size.height, visibleScreenFrame.height)
    let idealX = screenPoint.x - width / 2
    let idealY = screenPoint.y - height + 24
    let clampedX = min(max(idealX, visibleScreenFrame.minX), visibleScreenFrame.maxX - width)
    let clampedY = min(max(idealY, visibleScreenFrame.minY), visibleScreenFrame.maxY - height)
    return CGRect(x: clampedX, y: clampedY, width: width, height: height)
  }
}

/// Focused-window actions for a torn-off terminal window, bridged to the menu bar (`⌘W`, `⇧⌘M`).
struct DetachedWindowActions {
  let returnToWorkspace: () -> Void
  let closeTab: () -> Void
  var terminal: (() -> LocalTerminal?)?
}

extension WorkspaceLayout {
  /// Re-inserts a previously detached pane into the focused split, preserving its exact `id` and `key`.
  mutating func restoreDetached(_ pane: Pane) {
    if splits.contains(where: { $0.tabs.contains { $0.id == pane.id } }) {
      focus(pane.id)
      return
    }
    if splits[focusIndex].tabs.count == 1, splits[focusIndex].tabs[0].key == nil {
      splits[focusIndex].tabs[0] = pane
      splits[focusIndex].index = 0
    } else {
      splits[focusIndex].insert(pane, at: splits[focusIndex].tabs.count)
    }
  }
}

extension Workspace {
  func syncDetachedState() {
    local?.detachedShellIDs = detachedLocalShellIDs
    selectionChanged()
  }

  func hideReaders(detachLocal: Bool = true) {
    if detachLocal, detachedTabs.isEmpty {
      local?.detach()
    } else {
      let detachedIDs = Array(detachedLocalShellIDs)
      local?.detachedShellIDs = detachedLocalShellIDs
      local?.display(visible: detachedIDs, focused: nil)
    }
    showingReaders = false
    updateReaders()
  }

  func updateReaders() {
    let mainVisible = showingReaders ? layout.visible.compactMap(\.key) : []
    let detachedVisible = detachedTabs.values.compactMap(\.pane.key)
    let visible = mainVisible + detachedVisible
    for host in hosts {
      host.readSessions(Set(visible.filter { $0.hostId == host.id }.map(\.sessionId)))
    }
  }

  /// Every split's local terminal and every detached window stays live and reattaches after a relaunch.
  /// Only the focused split's (or active detached window's) terminal takes input.
  func displayLocal() {
    let live = !started || showingReaders
    let mainVisible = live ? layout.visible.compactMap { localShell($0.key)?.id } : []
    let detachedIDs = detachedLocalShellIDs
    local?.detachedShellIDs = detachedIDs
    var visible = mainVisible
    for id in detachedIDs where !visible.contains(id) {
      visible.append(id)
    }
    local?.display(
      visible: visible,
      focused: live ? localShell(selection)?.id : nil
    )
  }

  /// True when any detached window currently displays `key`.
  func isDetached(_ key: HostSessionKey) -> Bool {
    detachedTabs.values.contains { $0.pane.key == key }
  }

  /// Local shell IDs currently shown in detached windows.
  var detachedLocalShellIDs: Set<UUID> {
    Set(detachedTabs.values.compactMap { localShell($0.pane.key)?.id })
  }

  /// Resolves the target pane in the current layout for a specific pane ID or split.
  private func targetPaneForDetach(paneID: UUID? = nil, splitID: UUID? = nil) -> WorkspaceLayout.Pane? {
    if let paneID {
      return layout.panes.first { $0.id == paneID }
    }
    if let splitID {
      return layout.splits.first { $0.id == splitID }?.selected
    }
    return layout.focused
  }

  func canDetach(paneID: UUID? = nil, inSplit splitID: UUID? = nil) -> Bool {
    guard let pane = targetPaneForDetach(paneID: paneID, splitID: splitID),
          pane.key != nil,
          detachedTabs[pane.id] == nil
    else { return false }
    return true
  }

  /// Detaches a tab from the main Workspace layout into `detachedTabs` without closing its live terminal,
  /// and asks the app scene to open its native window.
  @discardableResult
  func moveTabToNewWindow(
    _ paneID: UUID? = nil,
    inSplit splitID: UUID? = nil,
    at screenPoint: CGPoint? = nil
  ) -> DetachedTab? {
    guard let pane = targetPaneForDetach(paneID: paneID, splitID: splitID),
          pane.key != nil,
          detachedTabs[pane.id] == nil
    else { return nil }
    let detached = DetachedTab(
      id: pane.id,
      pane: pane,
      folder: folderContext,
      initialScreenPoint: screenPoint
    )
    // Register detached BEFORE removing from `layout` so `layout.didSet` keeps the live attachment open.
    detachedTabs[pane.id] = detached
    layout.close(pane.id)
    syncDetachedState()
    openDetachedWindow?(detached.id)
    return detached
  }

  /// Consumes and clears the one-shot tear-off screen point for a detached window.
  func consumeDetachedScreenPoint(for id: UUID) -> CGPoint? {
    guard let point = detachedTabs[id]?.initialScreenPoint else { return nil }
    detachedTabs[id]?.initialScreenPoint = nil
    return point
  }

  /// Returns a detached tab back to its home folder (or paired readers) in the main Workspace window
  /// without interrupting its running terminal or agent.
  func returnDetachedTab(_ id: UUID, activateMain: Bool = true) {
    guard let detached = detachedTabs.removeValue(forKey: id) else { return }
    if let folder = detached.folder {
      var target = contexts.folders[folder] ?? .emptyFolder
      target.restoreDetached(detached.pane)
      contexts.folders[folder] = target
      if activateMain {
        local?.select(folder)
        contexts.path = folder
      }
    } else {
      var target = contexts.paired
      target.restoreDetached(detached.pane)
      contexts.paired = target
      if activateMain {
        contexts.path = nil
      }
    }
    syncDetachedState()
    if activateMain {
      bringMainWindowToFront?()
    }
  }

  /// Explicitly closes a detached tab (called after work confirmation if needed) and detaches its viewer
  /// unless another split in the main window still shows the same session.
  func closeDetachedTab(_ id: UUID) {
    guard let detached = detachedTabs.removeValue(forKey: id) else { return }
    explicitlyClosedDetachedIDs.insert(id)
    if let key = detached.pane.key, let shell = localShell(key), !isOpenInMainContexts(key), !isDetached(key) {
      local?.closeAttachment(shell.id)
    }
    syncDetachedState()
  }

  /// Called by a detached window's close notification: returns the tab to the main Workspace unless
  /// the user explicitly chose Close Tab or the app is terminating.
  func handleDetachedWindowClosed(_ id: UUID) {
    if explicitlyClosedDetachedIDs.remove(id) != nil {
      return
    }
    guard !isTerminating else { return }
    returnDetachedTab(id, activateMain: false)
  }

  /// Returns true when any folder or paired layout in the main Workspace currently holds `key`.
  private func isOpenInMainContexts(_ key: HostSessionKey) -> Bool {
    if contexts.paired.panes.contains(where: { $0.key == key }) {
      return true
    }
    return contexts.folders.values.contains { $0.panes.contains { $0.key == key } }
  }

  /// Merges any currently detached tabs back into a copy of `contexts` for crash- and quit-safe persistence.
  func contextsIncludingDetached() -> WorkspaceContexts {
    var merged = contexts
    for detached in detachedTabs.values {
      if let folder = detached.folder {
        var target = merged.folders[folder] ?? .emptyFolder
        target.restoreDetached(detached.pane)
        merged.folders[folder] = target
      } else {
        merged.paired.restoreDetached(detached.pane)
      }
    }
    return merged
  }

  /// Removes detached tabs tied to a forgotten host.
  func clearDetachedTabs(forHost hostID: String) {
    let removed = detachedTabs.values.filter { $0.pane.key?.hostId == hostID }
    for item in removed {
      detachedTabs.removeValue(forKey: item.id)
      explicitlyClosedDetachedIDs.insert(item.id)
    }
  }
}

extension SplitTabBar {
  func handleTabDragSession(_ session: DragSession, paneID: UUID, anchor: TabBarWindowAnchorBox) {
    switch session.phase {
    case .initial:
      tabDragBegan(paneID)
    case let .ended(operation):
      tabDragEnded(paneID, acceptedByOperation: operation != .cancel && operation != .forbidden, anchor: anchor)
    case .active, .dataTransferCompleted:
      break
    @unknown default:
      break
    }
  }

  /// A tab drag began, from the tab's SwiftUI `.draggable` or from its AppKit title.
  func tabDragBegan(_ paneID: UUID) {
    if workspace.lastAcceptedTabDropID == paneID {
      workspace.lastAcceptedTabDropID = nil
    }
  }

  /// A tab drag ended. One that no tab bar or other destination took, dropped outside the window or well below
  /// the tab bar, tears the tab off into its own window.
  func tabDragEnded(_ paneID: UUID, acceptedByOperation: Bool, anchor: TabBarWindowAnchorBox) {
    let acceptedByDrop = workspace.lastAcceptedTabDropID == paneID
    if acceptedByDrop {
      workspace.lastAcceptedTabDropID = nil
    }
    guard let frames = anchor.frames else { return }
    let dropPoint = NSEvent.mouseLocation
    if TabTearOffGeometry.shouldDetach(
      dropScreenPoint: dropPoint,
      sourceWindowFrame: frames.window,
      tabBarScreenFrame: frames.tabBar,
      acceptedInsideApp: acceptedByOperation || acceptedByDrop
    ) {
      workspace.moveTabToNewWindow(paneID, at: dropPoint)
    }
  }
}
