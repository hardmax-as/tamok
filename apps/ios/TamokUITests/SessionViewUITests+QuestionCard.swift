import XCTest

extension SessionViewUITests {
  func testPendingQuestionKeepsTheComposerClosedAndTheCustomKeyboardDismisses() {
    let app = launch()
    let row = element(app, "session-demo-cache")
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    row.tap()
    XCTAssertTrue(element(app, "composer-pending").waitForExistence(timeout: 10))
    element(app, "composer-pending").tap()
    XCTAssertFalse(element(app, "composer-field").exists)
    XCTAssertFalse(app.keyboards.firstMatch.exists)
    element(app, "question-custom-open").tap()
    let field = element(app, "question-custom-field")
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("Try a local cache")
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 1)
    element(app, "question-keyboard-done").tap()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "Try a local cache")
    element(app, "question-custom-send").tap()
    XCTAssertTrue(element(app, "composer-field").waitForExistence(timeout: 10))
    XCTAssertFalse(element(app, "question-custom-field").exists)
    let composer = element(app, "composer-field")
    composer.tap()
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 1)
    element(app, "composer-keyboard-done").tap()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
  }
}
