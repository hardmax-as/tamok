import AppKit
import SwiftTerm
import SwiftUI
import TamokClient
import TamokProtocol

/// SwiftTerm renders sanitized VT at PTY dimensions. A separate responder accepts only native
/// keyboard events and explicit paste, so emulator replies, mouse reports and focus never type.
struct MacTerminalSurface: NSViewRepresentable {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme
  @Environment(WorkspaceAppearanceStore.self) private var appearance: WorkspaceAppearanceStore?
  @Environment(TerminalPreferencesStore.self) private var terminalPreferences: TerminalPreferencesStore?
  let grid: TerminalGrid
  var backdrop: WorkspaceBackdrop?
  var terminalContrast: TerminalContrastLevel?
  var terminalFontSize: CGFloat?
  let canTakeFocus: () -> Bool
  let onInput: (Data) -> Void
  let onBlur: () -> Void
  let onOverflow: () -> Void
  /// Remote paired sessions upload dropped/pasted files over `AttachmentStore` (`TAM-244`); nil for local terminals.
  var onRemoteDropFiles: (([URL], Bool) -> Void)?
  var onRemotePaste: ((NSPasteboard, Bool) -> Bool)?

  func makeNSView(context _: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let view = KeyboardGrid()
    view.canTakeFocus = canTakeFocus
    view.onBlur = onBlur
    view.onRemoteDropFiles = onRemoteDropFiles
    view.onRemotePaste = onRemotePaste
    scroll.documentView = view
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context _: Context) {
    guard let view = scroll.documentView as? KeyboardGrid else { return }
    view.onInput = onInput
    view.onBlur = onBlur
    view.onOverflow = onOverflow
    view.onRemoteDropFiles = onRemoteDropFiles
    view.onRemotePaste = onRemotePaste
    view.onTextSizeStep = { [weak appearance] delta in appearance?.stepTerminalFontSize(by: delta) }
    let prefs = terminalPreferences?.snapshot ?? .default
    view.applyTerminalPreferences(prefs)
    let activeBackdrop = backdrop ?? appearance?.resolvedBackdrop(for: colorScheme) ?? .tamokdalen
    let activeContrast = terminalContrast ?? appearance?.terminalContrast ?? .standard
    view.applyTerminalTheme(
      .palette(for: activeBackdrop),
      minimumContrastRatio: activeContrast.ratio,
      reduceTransparency: reduceTransparency,
      fontSize: terminalFontSize ?? appearance?.terminalFontSize ?? WorkspaceAppearanceStore.defaultTerminalFontSize,
      fontFamily: prefs.fontFamily,
      cursorStyle: prefs.swiftTermCursorStyle
    )
    view.show(grid, reduceTransparency: reduceTransparency)
  }

  class KeyboardGrid: NSView {
    let renderer: TerminalInputView
    var canTakeFocus: (() -> Bool)?
    var onInput: ((Data) -> Void)?
    var onBlur: (() -> Void)?
    var onOverflow: (() -> Void)?
    var onRemoteDropFiles: (([URL], Bool) -> Void)? {
      didSet { updateDragRegistration() }
    }

    var onRemotePaste: ((NSPasteboard, Bool) -> Bool)?
    var onTextSizeStep: ((Int) -> Void)?
    var terminalPreferences = TerminalPreferencesSnapshot.default
    var pinchZoom = TerminalPinchZoomAccumulator()
    var isFocusingFindBar = false
    var pasteByteLimit = TerminalTurn.inputLimit
    var previous: TerminalGrid?
    var appliedTheme: AppliedTerminalTheme?
    override var isFlipped: Bool {
      true
    }

    override var acceptsFirstResponder: Bool {
      true
    }

    private let pasteboardOverride: NSPasteboard?

    init(
      pasteboard: NSPasteboard? = nil,
      renderer: TerminalInputView = TerminalInputView(
        frame: .zero, font: .monospacedSystemFont(ofSize: 13, weight: .regular),
        options: TerminalOptions(convertEol: true, scrollback: 0)
      )
    ) {
      self.renderer = renderer
      pasteboardOverride = pasteboard
      super.init(frame: .zero)
      renderer.keyboardClient = self
      renderer.allowMouseReporting = false
      renderer.installFindBarProvider()
      applyTerminalTheme(
        .palette(for: .tamokdalen),
        minimumContrastRatio: TerminalContrastLevel.standard.ratio,
        reduceTransparency: false
      )
      addSubview(renderer)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Terminal keyboard")
      setAccessibilityIdentifier("terminal.keyboard")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
      nil
    }

    func show(_ grid: TerminalGrid, reduceTransparency: Bool) {
      renderGrid(grid, reduceTransparency: reduceTransparency)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return (hit is NSScroller || renderer.isDescendantOfFindBar(hit)) ? hit : self
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
      }
      if let newWindow {
        NotificationCenter.default.addObserver(
          self,
          selector: #selector(lostKeyWindow),
          name: NSWindow.didResignKeyNotification,
          object: newWindow
        )
      }
      super.viewWillMove(toWindow: newWindow)
    }

    @objc private func lostKeyWindow() {
      cancelComposition()
      onBlur?()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observeClipView()
      guard let window, let canTakeFocus else { return }
      guard canTakeFocus(), window.isKeyWindow, window.makeFirstResponder(self) else {
        Task { @MainActor [weak self] in
          guard let self, self.window != nil else { return }
          onBlur?()
        }
        return
      }
    }

    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned {
        cancelComposition()
        if !isFocusingFindBar, !renderer.isFindBarFocused {
          onBlur?()
        }
      }
      return resigned
    }

    var hasKeyboardFocus: Bool {
      guard let window else { return false }
      return window.isKeyWindow && window.firstResponder === self
    }

    func accepts(_ event: NSEvent) -> Bool {
      hasKeyboardFocus && event.window === window
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard accepts(event) else { return super.performKeyEquivalent(with: event) }
      // Command editing chords reach the view before the menu. They type only into the focused terminal.
      if sendEditingKey(event) || handleTextSizeEqualsAlias(event) {
        return true
      }
      if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v":
          paste(nil)
          return true
        case "c" where canCopy:
          copy(nil)
          return true
        default:
          break
        }
      }
      return super.performKeyEquivalent(with: event)
    }

    /// The renderer's selection. Its input delegate is inert, so a click or drag never types.
    var canCopy: Bool {
      hasKeyboardFocus && renderer.selectionActive && renderer.getSelection()?.isEmpty == false
    }

    @objc func copy(_: Any?) {
      copyCurrentSelection()
    }

    override func selectAll(_: Any?) {
      renderer.selectAll()
    }

    override func magnify(with event: NSEvent) {
      if !handleTrackpadMagnify(event) {
        super.magnify(with: event)
      }
    }

    override func scrollWheel(with event: NSEvent) {
      let phases = event.phase.union(event.momentumPhase)
      renderer.beginScrolling()
      if enclosingScrollView != nil {
        super.scrollWheel(with: event)
      } else {
        renderer.scrollWheel(with: event)
      }
      renderer.geometryChanged(scrolled: true)
      if phases.isEmpty || !phases.isDisjoint(with: [.ended, .cancelled]) {
        renderer.endScrolling()
      }
    }

    override func keyDown(with event: NSEvent) {
      handleRemoteKeyDown(event)
    }

    override func insertText(_ value: Any) {
      guard hasKeyboardFocus else { return }
      unmarkText()
      if let text = (value as? NSAttributedString)?.string ?? value as? String {
        onInput?(Data(text.utf8))
      }
    }

    /// The clipboard Copy, Paste and a program's OSC 52 copy use: the test's own pasteboard, or `pasteboard()`.
    func clipboard() -> NSPasteboard? {
      pasteboardOverride ?? Self.pasteboard()
    }

    func compositionChanged(_: Bool) {}

    var acceptsFileDrop: Bool {
      onRemoteDropFiles != nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      remoteDraggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      draggingEntered(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      remotePerformDragOperation(sender)
    }
  }
}

extension MacTerminalSurface.KeyboardGrid {
  func handleTextSizeEqualsAlias(_ event: NSEvent) -> Bool {
    guard TerminalTextSizeShortcut.isUnshiftedEqualsAlias(for: event), let onTextSizeStep else { return false }
    onTextSizeStep(1)
    return true
  }

  /// Sends a macOS editing chord such as Command-Delete as its readline bytes.
  func sendEditingKey(_ event: NSEvent) -> Bool {
    guard !renderer.hasMarkedText(), let bytes = TerminalEditingKeys.bytes(for: event) else { return false }
    renderer.returnToCursor()
    onInput?(Data(bytes))
    return true
  }

  static func pasteboard(
    disposableID: String? = ProcessInfo.processInfo.environment["TAMOK_DISPOSABLE_WORKSPACE"]
  ) -> NSPasteboard? {
    #if DEBUG || TAMOK_KEYBOARD_FIXTURE
      // Disposable signed-app tests must never read or replace the desktop clipboard.
      if let id = disposableID, UUID(uuidString: id) != nil {
        return NSPasteboard(name: .init("local.tamok.test." + id))
      }
    #endif
    #if TAMOK_KEYBOARD_FIXTURE
      return nil
    #else
      return disposableID == nil ? .general : nil
    #endif
  }

  var remoteBracketedPasteMode: Bool {
    renderer.terminalInputStateSnapshot()?.bracketedPasteMode ?? false
  }

  @objc func paste(_: Any?) {
    guard hasKeyboardFocus, let pasteboard = clipboard() else { return }
    let mode = remoteBracketedPasteMode
    if let onRemotePaste, onRemotePaste(pasteboard, mode) {
      return
    }
    guard let text = pasteboard.string(forType: .string),
          let bracketed = renderer.terminalInputStateSnapshot()?.bracketedPasteMode else { return }
    guard text.utf8.count <= pasteByteLimit else {
      onOverflow?()
      return
    }
    let clean = text.unicodeScalars.filter { $0.value >= 32 && !(127 ... 159).contains($0.value) ||
      [9, 10, 13].contains($0.value)
    }
    let body = String(clean).replacingOccurrences(of: "\r\n", with: "\n")
    let encoded = bracketed ? "\u{1B}[200~" + body + "\u{1B}[201~" : body.replacingOccurrences(of: "\n", with: "\r")
    renderer.returnToCursor()
    onInput?(Data(encoded.utf8))
  }

  func updateDragRegistration() {
    if acceptsFileDrop {
      registerForDraggedTypes([.fileURL])
      renderer.registerForDraggedTypes([.fileURL])
    } else {
      unregisterDraggedTypes()
      renderer.unregisterDraggedTypes()
    }
  }

  func remoteDraggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard onRemoteDropFiles != nil,
          !PreparedAttachmentFile.extractFileURLs(from: sender.draggingPasteboard).isEmpty
    else {
      return []
    }
    return .copy
  }

  func remotePerformDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard let onRemoteDropFiles else { return false }
    let urls = PreparedAttachmentFile.extractFileURLs(from: sender.draggingPasteboard)
    guard !urls.isEmpty else { return false }
    let mode = remoteBracketedPasteMode
    onRemoteDropFiles(urls, mode)
    return true
  }
}

extension MacTerminalSurface.KeyboardGrid: NSMenuItemValidation {
  /// Edit > Copy is available only while the focused terminal has a selection. Writing Tools is never offered:
  /// NSResponder implements `showWritingTools:`, so its menu items stay enabled unless the terminal refuses them.
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(copy(_:)): canCopy
    case #selector(selectAll(_:)): hasKeyboardFocus
    case #selector(showWritingTools(_:)): false
    default: true
    }
  }

  /// A Writing Tools request from elsewhere, such as a context menu or a shortcut, does nothing in a terminal.
  override func showWritingTools(_: Any?) {}
}
