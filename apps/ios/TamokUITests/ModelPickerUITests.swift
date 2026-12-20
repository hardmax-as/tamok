import XCTest

@MainActor
final class ModelPickerUITests: TimedUITestCase {
  func testSwitchingFieldsAndValidatingACustomModel() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    let row = element(app, "session-demo-ci")
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    for _ in 0 ..< 4 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    row.tap()
    let chip = element(app, "session-model-chip")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    chip.tap()
    XCTAssertTrue(element(app, "model-option-gpt-6-sol").waitForExistence(timeout: 5))
    app.segmentedControls["model-setting"].buttons["Effort"].tap()
    XCTAssertTrue(element(app, "model-option-high").waitForExistence(timeout: 5))
    app.segmentedControls["model-setting"].buttons["Model"].tap()
    element(app, "model-option-other").tap()
    let field = element(app, "model-other")
    field.tap()
    field.typeText("bad;value")
    XCTAssertFalse(element(app, "model-switch").isEnabled)
  }

  private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }
}
