import AppKit
import SwiftTerm

/// SwiftTerm lays out the marked text. AppKit asks Tamok's focused keyboard responder for its screen geometry.
/// Local terminals subclass it to answer the program's queries themselves (`LocalPointerRenderer`, TAM-192).
class TerminalInputView: TerminalView, NSTextInputTraits {
  weak var keyboardClient: MacTerminalSurface.KeyboardGrid?
  private weak var activeFindBar: TamokTerminalFindBarView?
  private var compositionSelection = NSRange(location: 0, length: 0)
  private var compositionCaret: CGRect?
  private var compositionSize: CGSize?
  private var refreshPending = false
  private var scrollPending = false
  private var previousScrollPosition: Double?
  private var previousAnchor: CGRect?
  private weak var resizingContext: NSTextInputContext?

  var inlinePredictionType: NSTextInputTraitType {
    get { .no }
    set { _ = newValue }
  }

  var writingToolsBehavior: NSWritingToolsBehavior {
    get { .none }
    set { _ = newValue }
  }

  var documentVisibleRect: NSRect {
    window?.convertToScreen(convert(visibleRect, to: nil)) ?? .zero
  }

  var unionRectInVisibleSelectedRange: NSRect {
    refreshComposition()
    // The input document is the preedit. A drag selection in terminal output is for Copy.
    let selected = selectedRange()
    if let overlay = markedOverlay, selected.length > 0, let layout = overlay.layoutManager,
       let container = overlay.textContainer
    {
      let glyphs = layout.glyphRange(forCharacterRange: selected, actualCharacterRange: nil)
      let origin = overlay.textContainerOrigin
      let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
      if let window {
        let visible = window.convertToScreen(overlay.convert(rect, to: nil)).intersection(documentVisibleRect)
        return visible.isNull ? .zero : visible
      }
    }
    let rect = firstRect(forCharacterRange: selected, actualRange: nil)
    let visible = documentVisibleRect
    guard rect.minX >= visible.minX, rect.minX <= visible.maxX,
          rect.maxY > visible.minY, rect.minY < visible.maxY else { return .zero }
    let bottom = max(rect.minY, visible.minY)
    return NSRect(x: rect.minX, y: bottom, width: 0, height: min(rect.maxY, visible.maxY) - bottom)
  }

  private var markedOverlay: NSTextView? {
    guard hasMarkedText() else { return nil }
    return subviews.compactMap { $0 as? NSTextView }.first
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    if !hasMarkedText(), Self.length(of: string) > 0 {
      returnToCursor()
    }
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    let length = markedRange().length
    let start = min(max(0, selectedRange.location), length)
    compositionSelection = NSRange(location: start, length: min(max(0, selectedRange.length), length - start))
    compositionCaret = caretFrame
    compositionSize = bounds.size
    // Where the input method saw the clause; output that moves it from here is reported as a scroll.
    previousAnchor = hasMarkedText() ? firstRect(forCharacterRange: compositionSelection, actualRange: nil) : nil
    selectionUpdated()
  }

  private static func length(of string: Any) -> Int {
    (string as? NSAttributedString)?.length ?? (string as? String)?.utf16.count ?? 0
  }

  /// A composition or keyboard input starts at the live cursor. Scrolled back into the scrollback, return to the
  /// bottom so typed text and IME preedit stay visible.
  func returnToCursor() {
    guard canScroll, scrollPosition < 1 else { return }
    scroll(toPosition: 1)
  }

  override func unmarkText() {
    let changed = hasMarkedText()
    super.unmarkText()
    if changed {
      selectionUpdated()
    }
  }

  override func selectedRange() -> NSRange {
    hasMarkedText() ? compositionSelection : NSRange(location: 0, length: 0)
  }

  /// The pinned renderer caches its marked overlay's layout when setMarkedText is called.
  /// Reapply that same preedit if the grid moves, including a wrap in the last column.
  private func refreshComposition() {
    guard hasMarkedText(), compositionCaret != caretFrame || compositionSize != bounds.size,
          let marked = attributedSubstring(forProposedRange: markedRange(), actualRange: nil) else { return }
    compositionCaret = caretFrame
    compositionSize = bounds.size
    super.setMarkedText(
      marked, selectedRange: compositionSelection, replacementRange: NSRange(location: NSNotFound, length: 0)
    )
  }

  override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    refreshComposition()
    if let overlay = markedOverlay, range.location >= 0, range.location <= markedRange().length {
      let available = markedRange().length - range.location
      let clamped = NSRange(location: range.location, length: min(max(0, range.length), available))
      let rect = overlay.firstRect(forCharacterRange: clamped, actualRange: actualRange)
      if rect.height > 0 {
        return rect
      }
    }
    return super.firstRect(forCharacterRange: range, actualRange: actualRange)
  }

  override func characterIndex(for point: NSPoint) -> Int {
    markedOverlay?.characterIndex(for: point) ?? 0
  }

  private var clientContext: NSTextInputContext? {
    guard keyboardClient?.hasKeyboardFocus == true else { return nil }
    return keyboardClient?.inputContext
  }

  func selectionUpdated() {
    guard let context = clientContext else { return }
    context.invalidateCharacterCoordinates()
    context.textInputClientDidUpdateSelection()
  }

  override nonisolated func selectionChanged(source: Terminal) {
    super.selectionChanged(source: source)
    DispatchQueue.main.async { [weak self] in self?.selectionUpdated() }
  }

  func scrolled(to position: Double) {
    guard previousScrollPosition != position else { return }
    previousScrollPosition = position
    geometryChanged(scrolled: true)
  }

  /// SwiftTerm's scroll and damage callbacks precede the final caret placement in a rendered frame.
  func geometryChanged(scrolled: Bool = false) {
    guard keyboardClient?.hasKeyboardFocus == true else { return }
    scrollPending = scrollPending || scrolled
    guard !refreshPending else { return }
    refreshPending = true
    DispatchQueue.main.async { [weak self] in self?.refreshGeometry() }
  }

  private func refreshGeometry() {
    refreshPending = false
    let scrolled = scrollPending
    scrollPending = false
    guard let context = clientContext else { return }
    let anchor = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
    guard scrolled || previousAnchor != anchor else { return }
    // Output that moves a composing clause moves it on screen as a scroll would; the input method hears the same.
    let moved = hasMarkedText() && previousAnchor != nil && previousAnchor != anchor
    previousAnchor = anchor
    context.invalidateCharacterCoordinates()
    if scrolled || moved {
      context.textInputClientDidScroll()
    }
    context.textInputClientDidUpdateSelection()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    geometryChanged(scrolled: true)
  }

  override func viewWillStartLiveResize() {
    super.viewWillStartLiveResize()
    beginScrolling()
  }

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    endScrolling()
  }

  func beginScrolling() {
    guard resizingContext == nil, let context = clientContext else { return }
    resizingContext = context
    context.textInputClientWillStartScrollingOrZooming()
  }

  func endScrolling() {
    guard let context = resizingContext else { return }
    resizingContext = nil
    if refreshPending {
      refreshGeometry()
    }
    context.invalidateCharacterCoordinates()
    context.textInputClientDidEndScrollingOrZooming()
  }

  /// Forward file drags to `KeyboardGrid` / `LocalTerminal` for both remote uploads (`TAM-244`) and local drops.
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    if let client = keyboardClient, client.acceptsFileDrop {
      return client.draggingEntered(sender)
    }
    return super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    if let client = keyboardClient, client.acceptsFileDrop {
      return client.draggingUpdated(sender)
    }
    return super.draggingUpdated(sender)
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    if let client = keyboardClient, client.acceptsFileDrop {
      return client.performDragOperation(sender)
    }
    return super.performDragOperation(sender)
  }

  func installFindBarProvider() {
    findBarProvider = { [weak self] in
      let bar = TamokTerminalFindBarView()
      bar.onDidClose = { [weak self] in
        if let client = self?.keyboardClient, let window = client.window {
          window.makeFirstResponder(client)
        }
      }
      self?.activeFindBar = bar
      return bar
    }
  }

  var isFindBarVisible: Bool {
    guard let bar = activeFindBar else { return false }
    return !bar.isHidden && bar.superview != nil
  }

  var isFindBarFocused: Bool {
    guard let bar = activeFindBar, !bar.isHidden, let responder = window?.firstResponder as? NSView else {
      return false
    }
    return responder === bar || responder.isDescendant(of: bar)
  }

  func isDescendantOfFindBar(_ view: NSView) -> Bool {
    guard let bar = activeFindBar, !bar.isHidden else { return false }
    return view === bar || view.isDescendant(of: bar)
  }
}
