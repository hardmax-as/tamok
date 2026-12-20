import AppKit
import Observation
import SwiftUI
import TamokClient

/// A tab's title in its split's tab bar. The selected tab of the focused split can take native
/// keyboard focus once it is attached to the window.
struct TabTitle: NSViewRepresentable {
  let pane: WorkspaceLayout.Pane
  let title: String
  let pairedStateLabel: String?
  let tooltip: String
  /// CPU and memory for the tooltip's second line (TAM-137). The button watches it itself, so a new sample changes
  /// the tooltip without redrawing the tab bar.
  let usage: @MainActor () -> String?
  let selected: Bool
  let focusToken: UUID?
  let focusedPane: () -> UUID?
  /// A click or a press selects the tab and focuses its split.
  let onSelect: () -> Void
  /// Keyboard focus arriving on the tab. Only the selected tab focuses its split this way.
  let onKeyFocus: () -> Void
  /// A press that moves past the drag threshold starts the same tab drag as the rest of the tab, because the
  /// button owns its mouse events and the tab's SwiftUI `.draggable` never sees them.
  let onDragBegan: () -> Void
  /// The drag ended; `true` when a destination took it.
  let onDragEnded: (_ accepted: Bool) -> Void

  static let maximumWidth: CGFloat = 220

  func makeNSView(context _: Context) -> TitleButton {
    let button = TitleButton()
    button.isBordered = false
    button.alignment = .left
    button.lineBreakMode = .byTruncatingTail
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    button.setAccessibilityIdentifier("reader.tab.\(pane.id)")
    button.target = button
    button.action = #selector(TitleButton.selectTab)
    return button
  }

  func updateNSView(_ button: TitleButton, context _: Context) {
    button.attributedTitle = NSAttributedString(string: title, attributes: [
      .font: NSFont.systemFont(ofSize: NSFont.systemFontSize - 1, weight: selected ? .semibold : .regular),
      .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor,
    ])
    button.setAccessibilityTitle(pairedStateLabel.map { "\(title), \($0)" } ?? title)
    button.showTooltip(tooltip, usageKey: pane.key, usage: usage)
    button.isSelectedTab = selected
    button.focusedPane = focusedPane
    button.onSelect = onSelect
    button.onKeyFocus = onKeyFocus
    button.paneID = pane.id
    button.onDragBegan = onDragBegan
    button.onDragEnded = onDragEnded
    button.updateFocus(token: focusToken, hasSession: pane.key != nil)
  }

  static func dismantleNSView(_ button: TitleButton, coordinator _: ()) {
    button.stopWatchingUsage()
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: TitleButton, context _: Context) -> CGSize? {
    let natural = nsView.intrinsicContentSize
    return CGSize(width: min(natural.width, proposal.width ?? .infinity, Self.maximumWidth), height: natural.height)
  }

  final class TitleButton: NSButton {
    /// How far a press must move before it becomes a drag instead of a click.
    static let dragThreshold: CGFloat = 4

    var isSelectedTab = false
    var focusedPane: (() -> UUID?)?
    var onSelect: (() -> Void)?
    var onKeyFocus: (() -> Void)?
    /// The tab a drag carries as its `tamok-tab:` payload. Without one the button keeps AppKit's own click tracking.
    var paneID: UUID?
    var onDragBegan: () -> Void = {}
    var onDragEnded: (_ accepted: Bool) -> Void = { _ in }
    /// Starts the AppKit drag session. Tests replace it to see the dragged item without a window server drag.
    var startDraggingSession: ((NSDraggingItem, TabDragSource) -> Void)?
    private var pressLocation: NSPoint?
    private var token: UUID?
    private var pendingFocus = false
    private var baseTooltip = ""
    private var usageLine: String?
    private var usageKey: HostSessionKey?
    private var usageWatch: Task<Void, Never>?

    /// Shows `text`, then the usage line whenever it changes. The watch restarts only for another session.
    func showTooltip(_ text: String, usageKey key: HostSessionKey?, usage: @escaping @MainActor () -> String?) {
      baseTooltip = text
      if key != usageKey || (key != nil && usageWatch == nil) {
        stopWatchingUsage()
        usageKey = key
        if key != nil {
          usageWatch = Task { [weak self] in
            for await line in Observations({ usage() }) {
              guard let self else { return }
              usageLine = line
              toolTip = [baseTooltip, line].compactMap(\.self).joined(separator: "\n")
            }
          }
        }
      }
      toolTip = [baseTooltip, usageLine].compactMap(\.self).joined(separator: "\n")
    }

    func stopWatchingUsage() {
      usageWatch?.cancel()
      usageWatch = nil
      usageKey = nil
      usageLine = nil
    }

    override var acceptsFirstResponder: Bool {
      true
    }

    override func accessibilityValue() -> Any? {
      isSelectedTab ? "Selected" : ""
    }

    override func isAccessibilitySelected() -> Bool {
      isSelectedTab
    }

    /// Tab, split and focus changes request focus. Selecting another sidebar row keeps focus in the list.
    func updateFocus(token: UUID?, hasSession: Bool) {
      guard token != self.token else { return }
      self.token = token
      pendingFocus = token != nil && hasSession
      focusWhenInstalled()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      focusWhenInstalled()
    }

    private func focusWhenInstalled() {
      guard pendingFocus, let window else { return }
      let responder = window.firstResponder
      let request = token
      DispatchQueue.main.async { [weak self] in
        guard let self, pendingFocus, token == request, self.window === window else { return }
        pendingFocus = false
        // An explicit entry or a click after the layout change owns the newer focus request. The
        // window itself holding focus means nobody claimed it, as when a closed split took the focus along.
        let current = window.firstResponder
        guard current === responder || current === window || current == nil else { return }
        window.makeFirstResponder(self)
      }
    }

    override func mouseDown(with event: NSEvent) {
      // A control-click opens the tab's context menu through AppKit's own handling.
      guard paneID != nil, !event.modifierFlags.contains(.control) else {
        pressLocation = nil
        return super.mouseDown(with: event)
      }
      // Not calling super keeps NSButton's tracking loop from swallowing the drag events.
      pressLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
      guard let start = pressLocation, let paneID else { return super.mouseDragged(with: event) }
      let location = event.locationInWindow
      guard hypot(location.x - start.x, location.y - start.y) >= Self.dragThreshold else { return }
      pressLocation = nil
      let writer = NSPasteboardItem()
      writer.setString(TabDragPayload.encode(paneID), forType: .string)
      let item = NSDraggingItem(pasteboardWriter: writer)
      item.setDraggingFrame(bounds, contents: snapshot())
      onDragBegan()
      let source = TabDragSource(onEnded: onDragEnded)
      if let startDraggingSession {
        startDraggingSession(item, source)
      } else {
        let session = beginDraggingSession(with: [item], event: event, source: source)
        // A drag nobody takes may tear the tab off into a window, so it should not slide back first.
        session.animatesToStartingPositionsOnCancelOrFail = false
      }
    }

    override func mouseUp(with event: NSEvent) {
      guard pressLocation != nil else { return super.mouseUp(with: event) }
      pressLocation = nil
      if bounds.contains(convert(event.locationInWindow, from: nil)) {
        sendAction(action, to: target)
      }
    }

    private func snapshot() -> NSImage {
      let image = NSImage(size: bounds.size)
      if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: rep)
        image.addRepresentation(rep)
      }
      return image
    }

    @objc func selectTab() {
      window?.makeFirstResponder(self)
      onSelect?()
    }

    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      // Split can focus a new tab before AppKit delivers the old tab's queued callback.
      let previous = focusedPane?()
      DispatchQueue.main.async { [weak self] in
        guard let self, window?.firstResponder === self, focusedPane?() == previous else { return }
        onKeyFocus?()
      }
      return true
    }
  }
}

/// The AppKit source of a tab drag started on a title. A drop that moves the tab to another split dismantles the
/// title button that started the drag, so the source is its own object and keeps itself alive until the drag ends.
final class TabDragSource: NSObject, NSDraggingSource {
  private let onEnded: (_ accepted: Bool) -> Void
  private var keepAlive: TabDragSource?

  init(onEnded: @escaping (_ accepted: Bool) -> Void) {
    self.onEnded = onEnded
    super.init()
    keepAlive = self
  }

  /// Tab drags stay inside Tamok: another app must never receive the `tamok-tab:` text, and a drop outside the
  /// window ends with no operation, which is what tears the tab off.
  nonisolated static func operationMask(for context: NSDraggingContext) -> NSDragOperation {
    context == .withinApplication ? [.move, .copy, .generic] : []
  }

  func draggingSession(_: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    Self.operationMask(for: context)
  }

  func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation: NSDragOperation) {
    finish(operation)
  }

  /// Reports whether a destination took the drag (an empty operation means nobody did) and lets the source go.
  /// AppKit ends a session once; the guard only keeps a second call harmless.
  func finish(_ operation: NSDragOperation) {
    guard keepAlive != nil else { return }
    keepAlive = nil
    onEnded(!operation.isEmpty)
  }
}
