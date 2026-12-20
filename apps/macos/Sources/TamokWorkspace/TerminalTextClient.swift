import AppKit

extension MacTerminalSurface.KeyboardGrid: NSTextInputClient, NSTextInputTraits {
  var inlinePredictionType: NSTextInputTraitType {
    get { renderer.inlinePredictionType }
    set { renderer.inlinePredictionType = newValue }
  }

  var writingToolsBehavior: NSWritingToolsBehavior {
    get { renderer.writingToolsBehavior }
    set { renderer.writingToolsBehavior = newValue }
  }

  func interpretTextKey(_ event: NSEvent) {
    guard let text = event.characters,
          !text.unicodeScalars.contains(where: { (0xF700 ... 0xF8FF).contains($0.value) }) else { return }
    if text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
      onInput?(Data(text.utf8))
    } else {
      interpretKeyEvents([event])
    }
  }

  func insertText(_ value: Any, replacementRange _: NSRange) {
    insertText(value)
  }

  func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
    guard hasKeyboardFocus else { return }
    renderer.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange)
    compositionChanged(renderer.hasMarkedText())
  }

  func unmarkText() {
    renderer.unmarkText()
    compositionChanged(false)
  }

  func observeClipView() {
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
    if window != nil, let clip = enclosingScrollView?.contentView {
      clip.postsBoundsChangedNotifications = true
      center.addObserver(self, selector: #selector(clipMoved), name: NSView.boundsDidChangeNotification, object: clip)
    }
  }

  @objc private func clipMoved() {
    renderer.geometryChanged(scrolled: true)
  }

  func cancelComposition() {
    renderer.endScrolling()
    guard renderer.hasMarkedText() else { return }
    unmarkText()
    inputContext?.discardMarkedText()
  }

  func selectedRange() -> NSRange {
    renderer.selectedRange()
  }

  func markedRange() -> NSRange {
    renderer.markedRange()
  }

  func hasMarkedText() -> Bool {
    renderer.hasMarkedText()
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    renderer.validAttributesForMarkedText()
  }

  func characterIndex(for point: NSPoint) -> Int {
    renderer.characterIndex(for: point)
  }

  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    renderer.firstRect(forCharacterRange: range, actualRange: actualRange)
  }

  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
    renderer.attributedSubstring(forProposedRange: range, actualRange: actualRange)
  }

  var unionRectInVisibleSelectedRange: NSRect {
    renderer.unionRectInVisibleSelectedRange
  }

  var documentVisibleRect: NSRect {
    renderer.documentVisibleRect
  }
}
