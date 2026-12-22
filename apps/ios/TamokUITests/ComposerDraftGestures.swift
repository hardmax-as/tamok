import XCTest

/// Gestures on a capped composer draft that scrolls inside its six visible lines (`PolishUITests`).
enum ComposerDraftGestures {
  /// Moves the caret to the start of the draft with the arrow keys, as a hardware keyboard does: up past the first
  /// line, then ⌘← to its start (⌘↑ does not reach this field). The text view scrolls that line into view. Sent to the
  /// app, not the field, so XCTest does not tap the middle of the text view first. Dragging to the top and tapping
  /// line 1 depended on how far each drag got, and on a hosted CI Mac the drags fell short.
  static func moveCaretToTheStart(_ app: XCUIApplication) {
    for _ in 0 ..< 20 {
      app.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
    }
    app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: .command)
  }

  /// Drags the draft down once and taps its top visible line, at fixed screen positions: looking the focused field up
  /// again between the gestures can scroll its caret back into view first. The drag holds still at its end, so the
  /// text does not coast on while the tap lands. Any drag that moves the text by one line shows an earlier line.
  static func dragDownAndTapTheTopLine(of field: XCUIElement, _ app: XCUIApplication) {
    let frame = field.frame
    let origin = app.coordinate(withNormalizedOffset: .zero)
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
      origin.withOffset(CGVector(dx: frame.minX + x * frame.width, dy: frame.minY + y * frame.height))
    }
    point(0.6, 0.16).press(
      forDuration: 0.05,
      thenDragTo: point(0.6, 0.9),
      withVelocity: .slow,
      thenHoldForDuration: 0.3
    )
    point(0.3, 0.09).tap()
  }
}
