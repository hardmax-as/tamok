import XCTest

@MainActor
final class ModelPickerUITests: TimedUITestCase {
  /// Model and effort are on one page: picking one, the other or both shows what will change before any tap sends.
  func testOnePageShowsWhatWillChangeAndValidatesACustomModel() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    InboxUITestNavigation.openSession(app, "demo-ci")
    let chip = element(app, "session-model-chip")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    chip.tap()
    XCTAssertTrue(element(app, "model-option-gpt-6-sol").waitForExistence(timeout: 5))
    element(app, "model-option-gpt-6-sol").tapWhenReady()
    let effort = element(app, "model-option-low")
    reveal(app, effort)
    effort.tap()
    reveal(app, element(app, "model-change-effort"))
    XCTAssertTrue(element(app, "model-change-model").exists)
    // Tapping a picked choice again keeps the current setting.
    revealAbove(app, effort)
    effort.tap()
    reveal(app, element(app, "model-change-model"))
    XCTAssertFalse(element(app, "model-change-effort").exists)
    let other = element(app, "model-option-other")
    revealAbove(app, other)
    other.tap()
    let field = element(app, "model-other")
    field.tap()
    field.typeText("bad;value\n")
    reveal(app, element(app, "model-changes-none"))
    reveal(app, element(app, "model-switch"))
    XCTAssertFalse(element(app, "model-switch").isEnabled)
  }

  /// The sheet is a lazy list: rows below the fold exist only once scrolled to. Judged by frame, not hittability,
  /// which XCUITest cannot always determine for a row under the keyboard.
  private func reveal(_ app: XCUIApplication, _ element: XCUIElement) {
    _ = element.waitForExistence(timeout: 2)
    ElementReadiness.attempt(6, until: onScreen(app, element)) {
      app.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(onScreen(app, element), "\(element) not reachable")
  }

  private func onScreen(_ app: XCUIApplication, _ element: XCUIElement) -> Bool {
    guard element.exists else { return false }
    let frame = element.frame
    return !frame.isEmpty && frame.minY >= 0 && frame.maxY <= app.frame.maxY
  }

  private func revealAbove(_ app: XCUIApplication, _ element: XCUIElement) {
    ElementReadiness.attempt(6, until: onScreen(app, element)) {
      app.swipeDown(velocity: .slow)
    }
    XCTAssertTrue(onScreen(app, element), "\(element) not reachable")
  }

  private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }
}
