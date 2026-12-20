import XCTest

/// Gestures on the live glass surface.
@MainActor
final class FjellglassUITests: TimedUITestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// A finger on the glass draws the lens without stealing the scroll or the row taps below it.
  func testTheLensDoesNotBlockTheInbox() {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    let card = element(app, "today-card")
    XCTAssertTrue(card.waitForExistence(timeout: 15))
    app.expandTodayIfNeeded()
    let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    start.press(forDuration: 0.6, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
    XCTAssertTrue(element(app, "today-agent-time").exists, "the card's text stays on top of the glass")
    element(app, "inbox").swipeUp()
    element(app, "inbox").swipeDown()
    element(app, "session-demo-auth").tap()
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 10))
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
