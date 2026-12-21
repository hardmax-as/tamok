import AppKit
import Darwin
import SwiftTerm
import TamokClient
import TamokProtocol

/// A saved tab names one zmx daemon. A restored tab attaches to it when a split shows it (`LocalWorkspace.display`).
struct LocalShell: Codable, Identifiable, Equatable {
  let id: UUID
  let folder: String
  var socket: SocketIdentity?
  var agent: StartAgent?
  /// The tab's own name (TAM-122), kept with this session's record; nil shows the folder's name.
  var customTitle: String?
  /// Last observed conversation/OSC title persisted so unvisited tabs show their title immediately after restart.
  var lastObservedTitle: String?
  /// The zmx executable that started the daemon. Nil for tabs saved before zmx 1.x support, all started by 0.8.1.
  var zmx: String?
  /// The protocol of the CLI at `zmx` when it started the daemon. zmx upgraded in place keeps the path while the
  /// old daemon runs on, so restore requires this too.
  var zmxProtocol: ZmxProtocol?
  /// The local terminal multiplexer that owns this tab (`nil` in older saved tabs means `.zmx`).
  var backend: LocalTerminalBackend?
  /// A SupaCode tab's zmx session (`supa-<tab id>`) this tab attaches to instead of a session of its own. Workspace
  /// only views it: it never starts, restarts or ends that session, and SupaCode stays attached too.
  var supaCodeSession: String?
  /// That tab's worktree in SupaCode's layout. Continuing its conversation stays inside it.
  var supaCodeWorktree: String?
  /// External Rosta session name (e.g. `rosta new <name>`) discovered in a watched rosta session folder.
  var rostaSession: String?
  var rostaDirectory: String? // The session folder discovery found `rostaSession` in; nil: `rosta.sessionsDirectory`.

  var effectiveBackend: LocalTerminalBackend {
    supaCodeSession != nil ? .zmx : (backend ?? .zmx)
  }

  var name: String {
    if let supaCodeSession, SupaCodeTab.isSessionName(supaCodeSession) {
      return supaCodeSession
    }
    if effectiveBackend == .rosta {
      if let rostaSession, LocalRostaExternalDiscovery.isValidSessionName(rostaSession) {
        return rostaSession
      }
      return "r-" + id.uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10)
    }
    return "tamok-" + id.uuidString.lowercased()
  }

  var title: String {
    title(in: folder)
  }

  func title(in directory: String) -> String {
    URL(filePath: directory, directoryHint: .isDirectory).lastPathComponent + (agent.map { " · " + $0.rawValue } ?? "")
  }

  /// At most this many characters in a tab's own name.
  nonisolated static let maxTabName = 80

  /// A typed tab name as one line of plain text, or nil when nothing is left (the folder's name again).
  nonisolated static func tabName(_ text: String) -> String? {
    let line = VTSanitizer.plainText(text).split(whereSeparator: \.isNewline).joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
    return line.isEmpty ? nil : String(line.prefix(maxTabName))
  }
}

extension LocalShell {
  init(id: UUID, folder: String, agent: StartAgent?, startedBy installation: ZmxInstallation) {
    self.init(
      id: id, folder: folder, agent: agent, zmx: installation.executable, zmxProtocol: ZmxProtocol(installation.abi),
      backend: .zmx
    )
  }

  init(id: UUID, folder: String, agent: StartAgent?, startedBy _: RostaInstallation) {
    self.init(id: id, folder: folder, agent: agent, backend: .rosta)
  }
}

/// `ZmxInstallation.ABI` as a saved tab records it.
nonisolated enum ZmxProtocol: String, Codable, Sendable {
  case packed081, version1

  init(_ abi: ZmxInstallation.ABI) {
    switch abi {
    case .packed081: self = .packed081
    case .version1: self = .version1
    }
  }
}

nonisolated struct SocketIdentity: Codable, Equatable, Sendable {
  let device: dev_t
  let inode: ino_t
  let seconds: Int
  let nanoseconds: Int

  init?(_ path: String) {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else { return nil }
    device = info.st_dev
    inode = info.st_ino
    seconds = info.st_birthtimespec.tv_sec
    nanoseconds = info.st_birthtimespec.tv_nsec
  }
}

/// Only the focused AppKit responder owns the attachment’s PTY writer.
final class LocalTerminal: MacTerminalSurface.KeyboardGrid, @preconcurrency LocalProcessDelegate, TerminalKeyboardHost {
  var process: LocalProcess?
  var rostaTransport: LocalRostaTransport?
  var directAttachRefused = false // The keeper refused the direct attach, so this view fell back to `rosta attach`.
  private(set) var isClosed = false
  let localRenderer: LocalPointerRenderer
  var modifyOtherKeys = ModifyOtherKeysTracker()
  private lazy var keyboard = TerminalKeyboardRouter(host: self)
  var didExit: (() -> Void)?
  /// Set by the split that shows this terminal. Keyboard focus arriving here focuses that split.
  var onFocusRequest: (() -> Void)?
  var contextMenuActions = TerminalContextMenuActions()
  private var forwardingFlagsChanged = false
  let signals = LocalTerminalSignals()
  private(set) lazy var titles = LocalTerminalTitle(signals: signals)
  var acceptsInput: () -> Bool = { true }
  /// True while this view is its shell's attachment, set by `LocalWorkspace`. Only that view answers the program's
  /// terminal queries, focused or not (TAM-192).
  var answersQueries: () -> Bool = { false }
  /// Metal while the terminal is in a window or warm, Core Graphics otherwise; see `TerminalRenderer`.
  var prefersMetal = TerminalRenderer.prefersMetal() {
    didSet { updateRenderer() }
  }

  /// Which hidden terminals keep Metal. Tests use their own.
  var warmth = TerminalWarmth.shared
  var hiddenDrawables = HiddenDrawables()
  var drawableReleaseDelay: Duration = .seconds(2)
  var drawableReleaseTask: Task<Void, Never>?
  var lastSentDimensions: (cols: Int, rows: Int)?

  var optionAsMetaKey = false
  var optionAsMetaSide: OptionMetaSide = .both
  var appliedScrollbackLines = TerminalPreferencesSnapshot.default.scrollbackLines
  var backspaceSendsControlH: Bool {
    renderer.backspaceSendsControlH
  }

  var swapsHorizontalArrowKeys: Bool {
    renderer.swapsHorizontalArrowKeys
  }

  var shouldSendCommandKeyToTerminal: ((NSEvent) -> Bool)? {
    nil
  }

  var keyboardModes: TerminalKeyboardModes {
    renderer.keyboardModes
  }

  /// Tests pass a private pasteboard. The app uses the clipboard chosen by `KeyboardGrid.pasteboard()`.
  init(pasteboard: NSPasteboard? = nil) {
    var options = TerminalOptions.default
    options.scrollback = 10000
    options.maximumOscBytes = 64 * 1024
    options.kittyGraphics.storageLimitBytesPerScreen = 0
    options.enableOsc8Hyperlinks = true
    localRenderer = LocalPointerRenderer(
      frame: .zero, font: .monospacedSystemFont(ofSize: 13, weight: .regular), options: options
    )
    super.init(pasteboard: pasteboard, renderer: localRenderer)
    renderer.allowMouseReporting = true
    renderer.linkReporting = .implicit
    renderer.linkHighlightMode = .hoverWithModifier
    renderer.resolvesLinksAgainstShellDirectory = true
    renderer.notifyUpdateChanges = true
    renderer.terminalDelegate = titles
    titles.copied = { [weak self] content in self?.programCopied(content) }
    titles.onSizeChanged = { [weak self] cols, rows in self?.sendWindowSize(columns: cols, rows: rows) }
    renderer.progressBarColor = .secondaryLabelColor
    pasteByteLimit = .max
    setFrameSize(NSSize(width: 720, height: 400))
    renderer.frame = bounds
    renderer.autoresizingMask = [.width, .height]
    onInput = { [weak self] data in self?.write(Array(data)) }
    onRemotePaste = { [weak self] pasteboard, bracketed in
      self?.handleLocalPaste(pasteboard: pasteboard, bracketedPasteMode: bracketed) ?? false
    }
    registerForDraggedTypes([.fileURL])
    renderer.registerForDraggedTypes([.fileURL])
    setAccessibilityIdentifier("local.terminal")
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    nil
  }

  /// The most bytes a program may put on the clipboard with one OSC 52 copy.
  static let maxProgramCopyBytes = 32 * 1024

  /// A program's OSC 52 copy (TAM-193) lands on the clipboard only while this split accepts keyboard input, and only
  /// as non-empty UTF-8 text up to `maxProgramCopyBytes`. Anything else is dropped. Reads never reach the program
  /// (`LocalTerminalTitle.clipboardRead`).
  func programCopied(_ content: Data) {
    guard !content.isEmpty, content.count <= Self.maxProgramCopyBytes, acceptsInput(), hasKeyboardFocus,
          let text = String(bytes: content, encoding: .utf8), let pasteboard = clipboard() else { return }
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  func terminate() {
    guard !isClosed else { return }
    isClosed = true
    cancelDrawableRelease()
    titles.stop()
    stopTransports()
    warmth.forget(self)
    if !renderer.updateUiClosed() {
      Task { [renderer] in
        for _ in 0 ..< 60 {
          try? await Task.sleep(for: .milliseconds(16))
          if renderer.updateUiClosed() {
            return
          }
        }
      }
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if let newWindow {
      cancelDrawableRelease()
      hiddenDrawables.restore(renderer, scale: newWindow.backingScaleFactor)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      warmth.hidden(self)
      if renderer.isUsingMetalRenderer {
        scheduleDrawableRelease()
      }
    } else {
      cancelDrawableRelease()
      warmth.shown(self)
      if renderer.frame.size != bounds.size {
        renderer.frame = bounds
      }
      HiddenDrawables.syncDrawableSize(of: renderer, scale: window?.backingScaleFactor)
      // Only send a PTY resize when dimensions actually changed while hidden; forcing SIGWINCH on every
      // tab switch causes TUI agents to repaint their entire screen unnecessarily.
      sendWindowSize()
      renderer.needsDisplay = true
    }
    if let window, window.isKeyWindow, acceptsInput() {
      window.makeFirstResponder(self)
    }
  }

  /// A click or Tab into another split's terminal focuses that split first, so its input gate
  /// opens before the next key arrives.
  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    onFocusRequest?()
    return true
  }

  /// The focused split's terminal stays mounted when focus returns to it, so it asks for the keyboard.
  func takeKeyboard() {
    DispatchQueue.main.async { [weak self] in
      guard let self, let window, window.isKeyWindow, acceptsInput(), window.firstResponder !== self else { return }
      window.makeFirstResponder(self)
    }
  }

  /// A terminal that loses the focused split gives up the keyboard. Its input gate is already closed.
  func yieldKeyboard() {
    if let window, window.firstResponder === self {
      window.makeFirstResponder(nil)
    }
  }

  override func layout() {
    super.layout()
    if let window {
      HiddenDrawables.syncDrawableSize(of: renderer, scale: window.backingScaleFactor)
      sendWindowSize()
    } else {
      rearmDrawableReleaseIfHidden()
    }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if let window {
      HiddenDrawables.syncDrawableSize(of: renderer, scale: window.backingScaleFactor)
    }
    sendWindowSize()
    rearmDrawableReleaseIfHidden()
  }

  func getWindowSize() -> winsize {
    let size = renderer.terminalDimensions
    return winsize(
      ws_row: UInt16(clamping: size.rows),
      ws_col: UInt16(clamping: size.cols),
      ws_xpixel: 0,
      ws_ypixel: 0
    )
  }

  func dataReceived(slice: ArraySlice<UInt8>) {
    guard !isClosed else { return }
    modifyOtherKeys.feed(slice)
    answer(localRenderer.showOutput(slice))
    rearmDrawableReleaseIfHidden()
  }

  /// Emulator replies to queries in live output. zmx redraws the screen for a viewer that attaches and replays no
  /// query, so a restored tab answers nothing stale (docs/versions/2026-12-05-local-terminal-input.md).
  private func answer(_ replies: [Data]) {
    guard !replies.isEmpty, answersQueries() else { return }
    let bytes = LocalTerminalReplies.allowed(replies)
    guard !bytes.isEmpty else { return }
    sendTransportBytes([UInt8](bytes))
  }

  override func keyDown(with event: NSEvent) {
    guard accepts(event), !sendEditingKey(event), !sendShiftEnter(event), !handleScrollShortcut(event) else { return }
    if event.modifierFlags.contains(.command) {
      // Menu shortcuts stay menu actions. A Command key is never encoded for the program.
      _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
      return
    }
    keyboard.keyDown(event)
  }

  override func keyUp(with event: NSEvent) {
    if accepts(event) {
      keyboard.keyUp(event)
    }
  }

  override func flagsChanged(with event: NSEvent) {
    guard !forwardingFlagsChanged else { return }
    if accepts(event) {
      keyboard.flagsChanged(event)
      forwardingFlagsChanged = true
      defer { forwardingFlagsChanged = false }
      renderer.flagsChanged(with: event)
    }
  }

  override func doCommand(by selector: Selector) {
    if hasKeyboardFocus {
      keyboard.doCommand(selector)
    }
  }

  override func compositionChanged(_ composing: Bool) {
    keyboard.markedTextChanged(composing: composing)
  }

  override func insertText(_ value: Any) {
    guard hasKeyboardFocus else { return }
    renderer.unmarkText()
    if let text = value as? String {
      keyboard.insertText(text)
    } else if let text = value as? NSAttributedString {
      keyboard.insertText(text.string)
    }
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned {
      keyboard.focusLost()
    }
    return resigned
  }

  override var acceptsFileDrop: Bool {
    !isClosed && hasActiveTransport
  }

  func writeFromKeyboard(_ bytes: [UInt8]) {
    guard acceptsInput(), hasKeyboardFocus else { return }
    renderer.returnToCursor()
    write(bytes)
  }

  func write(_ bytes: [UInt8]) {
    guard acceptsInput(), hasKeyboardFocus, hasActiveTransport else { return }
    signals.acknowledge()
    sendTransportBytes(bytes)
  }
}
