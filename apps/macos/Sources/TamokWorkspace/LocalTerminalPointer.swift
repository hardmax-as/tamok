import AppKit
import SwiftTerm

/// SwiftTerm 1.99.5 normally dispatches mouse reports and terminal replies to the same delegate
/// asynchronously. Bytes produced on the stack of a native pointer event are pointer input. Bytes produced while
/// parsing PTY output are replies to the program's queries, one per call (TAM-192).
final class LocalPointerRenderer: TerminalInputView {
  struct SelectionRange: Equatable {
    var start: Position
    var end: Position
  }

  fileprivate struct PreservedSelection {
    let range: SelectionRange
    let input: TerminalInputStateSnapshot
  }

  private var pointerBytes: Data?
  private var replies: [Data]?
  /// Bytes kept for the current output chunk, and whether a reply has already not fitted (TAM-192).
  private var replyBytes = 0
  private var repliesFull = false
  /// Last user-selected buffer range, restored synchronously when dynamic TUI output (e.g. a spinner)
  /// triggers SwiftTerm's `clearIfSelectedContentChanged` on the same screen buffer.
  private var trackedSelection: SelectionRange?
  private var dragAnchor: Position?
  private var dragClickCount = 0
  private var didDragSelection = false

  override nonisolated func send(source _: Terminal, data: ArraySlice<UInt8>) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { collect(data) }
  }

  private func collect(_ bytes: ArraySlice<UInt8>) {
    if pointerBytes != nil {
      pointerBytes?.append(contentsOf: bytes)
    } else if replies != nil {
      keepReply(bytes)
    }
  }

  /// Applies the reply limits before keeping anything: an over-long reply is never copied, and once one allowed reply
  /// does not fit the chunk's budget, nothing after it is kept. A query that makes SwiftTerm emit many replies
  /// leaves at most `LocalTerminalReplies.maxBytesPerOutput` bytes behind.
  private func keepReply(_ bytes: ArraySlice<UInt8>) {
    guard !repliesFull, bytes.count <= LocalTerminalReplies.maxReplyBytes else { return }
    let reply = Data(bytes)
    guard LocalTerminalReplies.isEmulatorReply(reply) else { return }
    guard replyBytes + reply.count <= LocalTerminalReplies.maxBytesPerOutput else {
      repliesFull = true
      return
    }
    replies?.append(reply)
    replyBytes += reply.count
  }

  func collectPointerBytes(_ bytes: ArraySlice<UInt8>) {
    pointerBytes?.append(contentsOf: bytes)
  }

  /// Parses output and returns the replies SwiftTerm produced for it. AppKit can run a nested event loop while
  /// processing a click, so output can arrive during a pointer event; its replies never count as pointer input.
  func showOutput(_ bytes: ArraySlice<UInt8>) -> [Data] {
    let pending = pointerBytes
    pointerBytes = nil
    replies = []
    replyBytes = 0
    repliesFull = false
    let preserved = captureSelectionToPreserve(before: bytes)
    feed(byteArray: bytes)
    if let preserved, !selectionActive {
      restorePreservedSelection(preserved)
    }
    let produced = replies ?? []
    replies = nil
    pointerBytes = pending
    return produced
  }

  func handlingPointer(_ handle: () -> Void) -> Data? {
    // An unhandled auxiliary button can travel up the responder chain to the grid again.
    guard pointerBytes == nil else { return nil }
    pointerBytes = Data()
    defer { pointerBytes = nil }
    handle()
    return pointerBytes
  }

  func clearTrackedSelection() {
    trackedSelection = nil
    dragAnchor = nil
    dragClickCount = 0
    didDragSelection = false
  }

  func selectAllPreserving() {
    selectAll()
    recordSelectAllRange()
  }

  func recordPrimaryMouseDown(_ event: NSEvent, reportedToProgram: Bool) {
    guard !reportedToProgram else { return }
    didDragSelection = false
    guard let hit = bufferPosition(for: event) else {
      if !selectionActive {
        clearTrackedSelection()
      }
      return
    }
    guard selectionActive else {
      trackedSelection = nil
      dragAnchor = hit
      dragClickCount = event.clickCount
      return
    }
    if event.clickCount == 1, event.modifierFlags.contains(.shift) {
      let anchor = trackedSelection?.start ?? dragAnchor ?? hit
      trackedSelection = SelectionRange(start: anchor, end: hit)
      dragAnchor = anchor
      dragClickCount = 1
    } else if event.clickCount >= 3 {
      let cols = max(1, terminalDimensions.cols)
      dragAnchor = hit
      dragClickCount = event.clickCount
      trackedSelection = SelectionRange(
        start: Position(col: 0, row: hit.row),
        end: Position(col: cols - 1, row: hit.row)
      )
    } else if event.clickCount == 2 {
      dragAnchor = hit
      dragClickCount = 2
      trackedSelection = wordSelectionRange(at: hit)
    }
  }

  func recordPrimaryMouseDragged(_ event: NSEvent, reportedToProgram: Bool) {
    guard !reportedToProgram, selectionActive, let hit = bufferPosition(for: event) else { return }
    didDragSelection = true
    updateDraggedSelection(to: hit)
  }

  func recordPrimaryMouseUp(_ event: NSEvent, reportedToProgram: Bool) {
    defer {
      dragAnchor = nil
      dragClickCount = 0
      didDragSelection = false
    }
    guard !reportedToProgram else { return }
    guard selectionActive else {
      trackedSelection = nil
      return
    }
    if didDragSelection, let hit = bufferPosition(for: event) {
      updateDraggedSelection(to: hit)
    }
  }
}

private extension LocalPointerRenderer {
  func updateDraggedSelection(to hit: Position) {
    if dragClickCount >= 3 {
      let anchorRow = dragAnchor?.row ?? hit.row
      let cols = max(1, terminalDimensions.cols)
      trackedSelection = SelectionRange(
        start: Position(col: 0, row: min(anchorRow, hit.row)),
        end: Position(col: cols - 1, row: max(anchorRow, hit.row))
      )
    } else {
      let anchor = trackedSelection?.start ?? dragAnchor ?? hit
      trackedSelection = SelectionRange(start: anchor, end: hit)
    }
  }

  func recordSelectAllRange() {
    guard selectionActive, let snapshot = terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) else {
      trackedSelection = nil
      return
    }
    let lastRow = max(0, snapshot.liveTopRow + snapshot.dimensions.rows - 1)
    let lastCol = max(0, snapshot.dimensions.cols - 1)
    trackedSelection = SelectionRange(start: Position(col: 0, row: 0), end: Position(col: lastCol, row: lastRow))
  }

  func bufferPosition(for event: NSEvent) -> Position? {
    let state = terminalStateSnapshot()
    let cols = state.dimensions.cols
    let rows = state.dimensions.rows
    guard cols > 0, rows > 0 else { return nil }
    let optimal = getOptimalFrameSize().size
    let scrollerWidth = subviews.compactMap { $0 as? NSScroller }
      .first(where: { !$0.isHidden && $0.scrollerStyle == .legacy })?.frame.width ?? 0
    let cellWidth = max(1, (optimal.width - scrollerWidth) / CGFloat(cols))
    let cellHeight = max(1, optimal.height / CGFloat(rows))
    let point = convert(event.locationInWindow, from: nil)
    let col = min(max(0, Int(point.x / cellWidth)), cols - 1)
    let screenRow = Int((frame.height - point.y) / cellHeight)
    return Position(col: col, row: max(0, screenRow + state.viewportRow))
  }

  func wordSelectionRange(at hit: Position) -> SelectionRange {
    guard let selected = getSelection(), !selected.isEmpty,
          let rowSnapshot = terminalStateSnapshot().visibleRows.first(where: { $0.row == hit.row })
    else {
      return SelectionRange(start: hit, end: hit)
    }
    let text = rowSnapshot.text
    var searchStart = text.startIndex
    while let match = text.range(of: selected, range: searchStart ..< text.endIndex) {
      let startCol = text.distance(from: text.startIndex, to: match.lowerBound)
      let endCol = text.distance(from: text.startIndex, to: match.upperBound)
      if hit.col >= startCol, hit.col <= endCol {
        return SelectionRange(
          start: Position(col: startCol, row: hit.row),
          end: Position(col: min(endCol, max(0, terminalDimensions.cols - 1)), row: hit.row)
        )
      }
      searchStart = match.upperBound
    }
    return SelectionRange(start: hit, end: hit)
  }

  func captureSelectionToPreserve(before bytes: ArraySlice<UInt8>) -> PreservedSelection? {
    guard selectionActive else { return nil }
    if Self.bytesContainSelectionReset(bytes) {
      trackedSelection = nil
      return nil
    }
    guard let range = trackedSelection, let input = terminalInputStateSnapshot() else { return nil }
    return PreservedSelection(range: range, input: input)
  }

  func restorePreservedSelection(_ preserved: PreservedSelection) {
    guard let after = terminalInputStateSnapshot(),
          after.isAlternateBuffer == preserved.input.isAlternateBuffer,
          after.dimensions == preserved.input.dimensions
    else {
      trackedSelection = nil
      return
    }
    setSelectionRange(start: preserved.range.start, end: preserved.range.end)
  }
}

extension LocalPointerRenderer {
  /// RIS (`ESC c`) and Erase Scrollback (`CSI 3 J`) intentionally invalidate existing selections.
  static func bytesContainSelectionReset(_ bytes: ArraySlice<UInt8>) -> Bool {
    guard bytes.count >= 2 else { return false }
    var index = bytes.startIndex
    let end = bytes.endIndex
    while index < end {
      if bytes[index] == 0x1B {
        let next = bytes.index(after: index)
        if next < end {
          let code = bytes[next]
          if code == 0x63 {
            return true
          }
          if code == 0x5B {
            let third = bytes.index(after: next)
            if third < end, bytes[third] == 0x33 {
              let fourth = bytes.index(after: third)
              if fourth < end, bytes[fourth] == 0x4A {
                return true
              }
            }
          }
        }
      }
      index = bytes.index(after: index)
    }
    return false
  }
}

extension LocalTerminal {
  private func forwardPointer(
    _ event: NSEvent,
    to handler: (NSEvent) -> Void,
    unhandled: ((NSEvent) -> Void)? = nil,
    after: ((Bool) -> Void)? = nil
  ) {
    guard let bytes = localRenderer.handlingPointer({ handler(event) }) else {
      unhandled?(event)
      return
    }
    after?(!bytes.isEmpty)
    if !bytes.isEmpty, acceptsInput(), hasKeyboardFocus {
      onInput?(bytes)
    }
  }

  override func selectAll(_: Any?) {
    localRenderer.selectAllPreserving()
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    forwardPointer(event, to: renderer.mouseDown, after: { [weak localRenderer] reported in
      localRenderer?.recordPrimaryMouseDown(event, reportedToProgram: reported)
    })
  }

  override func mouseDragged(with event: NSEvent) {
    forwardPointer(event, to: renderer.mouseDragged, after: { [weak localRenderer] reported in
      localRenderer?.recordPrimaryMouseDragged(event, reportedToProgram: reported)
    })
  }

  override func mouseUp(with event: NSEvent) {
    forwardPointer(event, to: renderer.mouseUp, after: { [weak self, weak localRenderer] reported in
      localRenderer?.recordPrimaryMouseUp(event, reportedToProgram: reported)
      if !reported, let self, terminalPreferences.copyOnSelect, hasNonEmptySelection {
        copySelectionFromMenu(nil)
      }
    })
  }

  override func mouseMoved(with event: NSEvent) {
    forwardPointer(event, to: renderer.mouseMoved)
  }

  private func shouldReportRightClick(for event: NSEvent) -> Bool {
    guard renderer.allowMouseReporting, !event.modifierFlags.contains(.shift),
          let state = renderer.terminalInputStateSnapshot()
    else { return false }
    return state.mouseMode != .off
  }

  override func rightMouseDown(with event: NSEvent) {
    if shouldReportRightClick(for: event) {
      forwardPointer(event, to: renderer.rightMouseDown, unhandled: super.rightMouseDown)
    } else {
      super.rightMouseDown(with: event)
    }
  }

  override func rightMouseDragged(with event: NSEvent) {
    if shouldReportRightClick(for: event) {
      forwardPointer(event, to: renderer.rightMouseDragged, unhandled: super.rightMouseDragged)
    } else {
      super.rightMouseDragged(with: event)
    }
  }

  override func rightMouseUp(with event: NSEvent) {
    if shouldReportRightClick(for: event) {
      forwardPointer(event, to: renderer.rightMouseUp, unhandled: super.rightMouseUp)
    } else {
      super.rightMouseUp(with: event)
    }
  }

  override func otherMouseDown(with event: NSEvent) {
    forwardPointer(event, to: renderer.otherMouseDown, unhandled: super.otherMouseDown)
  }

  override func otherMouseDragged(with event: NSEvent) {
    forwardPointer(event, to: renderer.otherMouseDragged, unhandled: super.otherMouseDragged)
  }

  override func otherMouseUp(with event: NSEvent) {
    forwardPointer(event, to: renderer.otherMouseUp, unhandled: super.otherMouseUp)
  }

  override func scrollWheel(with event: NSEvent) {
    forwardPointer(event, to: renderer.scrollWheel)
  }

  func keyboardRouterKeyDown(_: NSEvent) {}

  func keyboardRouter(send _: TerminalKeyEvent, bytes: [UInt8]) {
    writeFromKeyboard(bytes)
  }

  func keyboardRouter(send bytes: [UInt8]) {
    writeFromKeyboard(bytes)
  }

  func keyboardRouter(sendText text: String) {
    writeFromKeyboard(Array(text.utf8))
  }

  func keyboardRouterScrollPage(up: Bool) {
    if up {
      renderer.pageUp()
    } else {
      renderer.pageDown()
    }
  }
}
