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
    var isSelectedTab = false
    var focusedPane: (() -> UUID?)?
    var onSelect: (() -> Void)?
    var onKeyFocus: (() -> Void)?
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
