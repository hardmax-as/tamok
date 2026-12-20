import AppKit
import SwiftTerm
import TamokClient
import TamokProtocol

/// Supported terminal find actions routed from Edit > Find menu shortcuts (`⌘F`, `⌘G`, `⇧⌘G`, `⌘E`).
nonisolated enum TerminalFindCommand: Sendable {
  case showFindBar
  case findNext
  case findPrevious
  case useSelectionForFind
  case hideFindBar

  var textFinderAction: NSTextFinder.Action {
    switch self {
    case .showFindBar: .showFindInterface
    case .findNext: .nextMatch
    case .findPrevious: .previousMatch
    case .useSelectionForFind: .setSearchString
    case .hideFindBar: .hideFindInterface
    }
  }
}

/// Native macOS overlay find bar for SwiftTerm terminals with match counter, case/regex/word toggles,
/// and reliable focus return to `MacTerminalSurface.KeyboardGrid` / `LocalTerminal` on close.
final class TamokTerminalFindBarView: NSVisualEffectView, NSSearchFieldDelegate, TerminalFindBar {
  weak var findBarDelegate: TerminalFindBarDelegate?
  var onDidClose: (() -> Void)?

  private let searchField = NSSearchField()
  private let statusLabel = NSTextField(labelWithString: "")
  private let previousButton = NSButton()
  private let nextButton = NSButton()
  private let closeButton = NSButton()
  private let caseSensitiveButton = NSButton(checkboxWithTitle: "Aa", target: nil, action: nil)
  private let regexButton = NSButton(checkboxWithTitle: ".*", target: nil, action: nil)
  private let wholeWordButton = NSButton(checkboxWithTitle: "W", target: nil, action: nil)

  var showsMatchCount: Bool {
    true
  }

  var searchText: String {
    get { searchField.stringValue }
    set { searchField.stringValue = newValue }
  }

  var options: SearchOptions {
    SearchOptions(
      caseSensitive: caseSensitiveButton.state == .on,
      regex: regexButton.state == .on,
      wholeWord: wholeWordButton.state == .on
    )
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    configureLayout()
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    nil
  }

  func focusSearchField() {
    window?.makeFirstResponder(searchField)
  }

  func setFindStatus(_ status: TerminalFindStatus) {
    switch status {
    case .none:
      statusLabel.stringValue = ""
      statusLabel.textColor = .secondaryLabelColor
    case .found:
      statusLabel.stringValue = "Found"
      statusLabel.textColor = .secondaryLabelColor
    case let .matches(current, total, capped):
      let suffix = capped ? "+" : ""
      statusLabel.stringValue = current > 0 ? "\(current) / \(total)\(suffix)" : "\(total)\(suffix)"
      statusLabel.textColor = .secondaryLabelColor
    case .notFound:
      statusLabel.stringValue = "0 / 0"
      statusLabel.textColor = .systemOrange
    case let .message(text):
      statusLabel.stringValue = text
      statusLabel.textColor = .systemOrange
    }
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .arrow)
  }

  private func configureLayout() {
    configureSurface()
    configureControls()
    activateConstraints()
  }

  private func configureSurface() {
    wantsLayer = true
    material = .popover
    blendingMode = .withinWindow
    state = .active
    layer?.cornerRadius = 9
    layer?.masksToBounds = true
    layer?.borderWidth = 1
    layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
    setAccessibilityElement(false)
    setAccessibilityIdentifier("terminal.findBar")
  }

  private func configureControls() {
    searchField.placeholderString = "Find in terminal"
    searchField.delegate = self
    searchField.translatesAutoresizingMaskIntoConstraints = false
    searchField.sendsSearchStringImmediately = true
    searchField.target = self
    searchField.action = #selector(searchFieldAction)
    searchField.controlSize = .small
    searchField.setAccessibilityIdentifier("terminal.findBar.field")
    searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)

    statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.alignment = .right
    statusLabel.setContentHuggingPriority(.required, for: .horizontal)
    statusLabel.setAccessibilityIdentifier("terminal.findBar.status")

    configureButton(
      previousButton,
      symbol: "chevron.up",
      tooltip: "Previous Match (⇧⌘G)",
      action: #selector(previousTapped)
    )
    configureButton(nextButton, symbol: "chevron.down", tooltip: "Next Match (⌘G)", action: #selector(nextTapped))
    configureButton(closeButton, symbol: "xmark", tooltip: "Close Find Bar (Esc)", action: #selector(closeTapped))

    configureOption(caseSensitiveButton, tooltip: "Match Case")
    configureOption(regexButton, tooltip: "Regular Expression")
    configureOption(wholeWordButton, tooltip: "Whole Word")
  }

  private func activateConstraints() {
    let stack = NSStackView(views: [
      searchField,
      statusLabel,
      previousButton,
      nextButton,
      caseSensitiveButton,
      regexButton,
      wholeWordButton,
      closeButton,
    ])
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),
      widthAnchor.constraint(lessThanOrEqualToConstant: 560),
    ])
  }

  private func configureButton(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
    button.translatesAutoresizingMaskIntoConstraints = false
    button.bezelStyle = .texturedRounded
    button.setButtonType(.momentaryPushIn)
    button.controlSize = .small
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
    button.toolTip = tooltip
    button.target = self
    button.action = action
  }

  private func configureOption(_ button: NSButton, tooltip: String) {
    button.setButtonType(.switch)
    button.controlSize = .small
    button.font = .systemFont(ofSize: 11, weight: .medium)
    button.toolTip = tooltip
    button.target = self
    button.action = #selector(optionChanged)
  }

  @objc private func searchFieldAction() {
    let backward = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
    findBarDelegate?.findBar(self, findNext: !backward)
  }

  @objc private func previousTapped() {
    findBarDelegate?.findBar(self, findNext: false)
  }

  @objc private func nextTapped() {
    findBarDelegate?.findBar(self, findNext: true)
  }

  @objc private func closeTapped() {
    dismiss()
  }

  @objc private func optionChanged() {
    findBarDelegate?.findBarOptionsChanged(self)
  }

  func dismiss() {
    findBarDelegate?.findBarClose(self)
    onDidClose?()
  }

  func controlTextDidChange(_: Notification) {
    findBarDelegate?.findBarSearchTextChanged(self)
  }

  func control(_: NSControl, textView _: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      dismiss()
      return true
    }
    return false
  }
}

extension MacTerminalSurface.KeyboardGrid {
  func renderGrid(_ grid: TerminalGrid, reduceTransparency: Bool) {
    applyAppearance(reduceTransparency: reduceTransparency)
    guard grid != previous else { return }
    if previous?.columns != grid.columns || previous?.rows != grid.rows {
      renderer.resize(cols: grid.columns, rows: grid.rows)
      let measured = renderer.getOptimalFrameSize().size
      let size = NSSize(width: ceil(measured.width), height: ceil(measured.height))
      setFrameSize(size)
      renderer.setFrameSize(size)
    }
    previous = grid
    renderer
      .feed(text: "\u{1B}c\u{1B}[?25h" + VTSanitizer.sanitize(String(bytes: grid.vt, encoding: .utf8) ?? "\u{FFFD}"))
    renderer.setFrameSize(renderer.frame.size)
    renderer.geometryChanged(scrolled: true)
    if let snapshot = renderer.terminalContentSnapshot(region: .rows(0 ..< 0)) {
      setAccessibilityValue("Cursor row \(snapshot.cursorRow + 1), column \(snapshot.cursorColumn + 1)")
    }
  }

  func handleRemoteKeyDown(_ event: NSEvent) {
    guard accepts(event), !sendEditingKey(event), !sendShiftEnter(event), !event.modifierFlags.contains(.command),
          let state = renderer.terminalInputStateSnapshot() else { return }
    if renderer.hasMarkedText() {
      interpretKeyEvents([event])
      return
    }
    let arrow: String? = switch event.keyCode {
    case 123: "D"
    case 124: "C"
    case 125: "B"
    case 126: "A"
    default: nil
    }
    if let arrow {
      onInput?(Data(("\u{1B}" + (state.applicationCursor ? "O" : "[") + arrow).utf8))
    } else if event.modifierFlags.contains(.control),
              let text = event.charactersIgnoringModifiers?.uppercased(), text.utf8.count == 1,
              let letter = text.utf8.first, (64 ... 95).contains(letter)
    {
      onInput?(Data([letter & 31]))
    } else {
      interpretTextKey(event)
    }
  }

  func performTerminalFind(_ command: TerminalFindCommand) {
    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    item.tag = command.textFinderAction.rawValue
    isFocusingFindBar = (command == .showFindBar || command == .useSelectionForFind)
    defer { isFocusingFindBar = false }
    renderer.performTextFinderAction(item)
    if command == .hideFindBar {
      window?.makeFirstResponder(self)
    }
  }

  func copyCurrentSelection() {
    guard canCopy, let raw = renderer.getSelection(), let pasteboard = clipboard() else { return }
    let text = TerminalTextCopyFormatter.format(
      raw,
      trimTrailingWhitespace: terminalPreferences.trimTrailingWhitespaceOnCopy
    )
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  func handleTrackpadMagnify(_ event: NSEvent) -> Bool {
    guard terminalPreferences.pinchToZoom, let onTextSizeStep else { return false }
    let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
    let steps = pinchZoom.consume(magnification: event.magnification, ended: ended)
    if steps != 0 {
      onTextSizeStep(steps)
    }
    return true
  }
}
