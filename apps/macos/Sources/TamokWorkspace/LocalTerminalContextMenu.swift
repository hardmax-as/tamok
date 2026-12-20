import AppKit
import SwiftTerm

/// Split-pane callbacks wired into `LocalTerminal` so its right-click context menu can split without coupling to
/// SwiftUI state.
struct TerminalContextMenuActions {
  var canSplit: () -> Bool = { false }
  var splitRight: (() -> Void)?
  var splitDown: (() -> Void)?
}

extension LocalTerminal {
  override func menu(for event: NSEvent) -> NSMenu? {
    let point = convert(event.locationInWindow, from: nil)
    return contextMenu(at: point)
  }

  /// Builds the native macOS right-click menu for a point in `LocalTerminal` bounds.
  func contextMenu(at pointInTerminal: NSPoint) -> NSMenu {
    let menu = NSMenu(title: "Terminal")
    menu.autoenablesItems = false

    addLinkMenuItems(to: menu, at: pointInTerminal)
    addEditMenuItems(to: menu)
    menu.addItem(.separator())
    menu.addItem(makeMenuItem(title: "Clear Scrollback", action: #selector(clearTerminalScrollback(_:)), enabled: true))
    menu.addItem(makeMenuItem(title: "Reset Terminal", action: #selector(resetTerminalState(_:)), enabled: true))
    addSplitMenuItems(to: menu)
    return menu
  }

  private func addLinkMenuItems(to menu: NSMenu, at point: NSPoint) {
    guard let url = linkURL(at: point) else { return }
    let openItem = makeMenuItem(title: "Open Link", action: #selector(openContextLink(_:)), enabled: true)
    openItem.representedObject = url
    menu.addItem(openItem)

    let copyLinkItem = makeMenuItem(title: "Copy Link", action: #selector(copyContextLink(_:)), enabled: true)
    copyLinkItem.representedObject = url
    menu.addItem(copyLinkItem)
    menu.addItem(.separator())
  }

  private func addEditMenuItems(to menu: NSMenu) {
    menu.addItem(
      makeMenuItem(title: "Copy", action: #selector(copySelectionFromMenu(_:)), enabled: hasNonEmptySelection)
    )
    menu.addItem(
      makeMenuItem(title: "Paste", action: #selector(pasteFromContextMenu(_:)), enabled: canPasteFromContextMenu)
    )
    menu.addItem(makeMenuItem(title: "Select All", action: #selector(selectAllTerminal(_:)), enabled: true))
  }

  private func addSplitMenuItems(to menu: NSMenu) {
    guard contextMenuActions.splitRight != nil || contextMenuActions.splitDown != nil else { return }
    menu.addItem(.separator())
    let canSplit = contextMenuActions.canSplit()
    if contextMenuActions.splitRight != nil {
      menu.addItem(makeMenuItem(title: "Split Right", action: #selector(splitTerminalRight(_:)), enabled: canSplit))
    }
    if contextMenuActions.splitDown != nil {
      menu.addItem(makeMenuItem(title: "Split Down", action: #selector(splitTerminalDown(_:)), enabled: canSplit))
    }
  }

  private func makeMenuItem(title: String, action: Selector, enabled: Bool) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    item.isEnabled = enabled
    return item
  }

  var hasNonEmptySelection: Bool {
    renderer.selectionActive && renderer.getSelection()?.isEmpty == false
  }

  var canPasteFromContextMenu: Bool {
    guard acceptsInput(), hasActiveTransport, let pasteboard = clipboard() else { return false }
    return pasteboard.string(forType: .string)?.isEmpty == false
  }

  /// Resolves a validated web link under `pointInTerminal` from the visible SwiftTerm viewport.
  func linkURL(at pointInTerminal: NSPoint) -> URL? {
    let dims = renderer.terminalDimensions
    guard dims.cols > 0, dims.rows > 0 else { return nil }
    let pointInRenderer = convert(pointInTerminal, to: renderer)
    guard renderer.bounds.contains(pointInRenderer) else { return nil }

    let optimal = renderer.getOptimalFrameSize().size
    let rowHeight = optimal.height > 0 ? optimal.height / CGFloat(dims.rows)
      : renderer.bounds.height / CGFloat(dims.rows)
    let colWidth = optimal.width > 0 ? optimal.width / CGFloat(dims.cols)
      : renderer.bounds.width / CGFloat(dims.cols)
    guard rowHeight > 0, colWidth > 0 else { return nil }

    let row = min(max(0, Int((renderer.bounds.height - pointInRenderer.y) / rowHeight)), dims.rows - 1)
    let col = min(max(0, Int(pointInRenderer.x / colWidth)), dims.cols - 1)
    guard let snapshot = renderer.terminalContentSnapshot(region: .viewport) else { return nil }
    return TerminalLinkOpener.urlAt(column: col, row: row, in: snapshot.rows)
  }

  @objc func openContextLink(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }
    titles.openLink(url)
  }

  @objc func copyContextLink(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL, let pasteboard = clipboard() else { return }
    pasteboard.clearContents()
    pasteboard.setString(url.absoluteString, forType: .string)
  }

  @objc func copySelectionFromMenu(_: Any?) {
    guard hasNonEmptySelection, let raw = renderer.getSelection(), let pasteboard = clipboard() else { return }
    let text = TerminalTextCopyFormatter.format(
      raw,
      trimTrailingWhitespace: terminalPreferences.trimTrailingWhitespaceOnCopy
    )
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  @objc func pasteFromContextMenu(_: Any?) {
    guard acceptsInput(), hasActiveTransport else { return }
    window?.makeFirstResponder(self)
    paste(nil)
  }

  @objc func selectAllTerminal(_: Any?) {
    localRenderer.selectAllPreserving()
  }

  @objc func clearTerminalScrollback(_: Any?) {
    localRenderer.clearTrackedSelection()
    renderer.clearScrollback()
  }

  @objc func resetTerminalState(_: Any?) {
    localRenderer.clearTrackedSelection()
    modifyOtherKeys = ModifyOtherKeysTracker()
    renderer.resetToInitialState()
    sendWindowSize(force: true)
  }

  @objc func splitTerminalRight(_: Any?) {
    contextMenuActions.splitRight?()
  }

  @objc func splitTerminalDown(_: Any?) {
    contextMenuActions.splitDown?()
  }
}
