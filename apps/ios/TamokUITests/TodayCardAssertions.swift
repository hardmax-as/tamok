import XCTest

@MainActor
extension XCUIApplication {
  /// Expands the Today card and returns once it has finished growing: a drag or a frame read taken while the card
  /// still animates lands on the old layout.
  func expandTodayIfNeeded(file: StaticString = #filePath, line: UInt = #line) {
    let disclosure = buttons["today-disclosure"]
    XCTAssertTrue(disclosure.waitForExistence(timeout: 15), file: file, line: line)
    if disclosure.value as? String != "Expanded" {
      disclosure.tap()
    }
    XCTAssertTrue(disclosure.waitUntil("value == %@", "Expanded"), "the Today card expands", file: file, line: line)
    let card = descendants(matching: .any)["today-card"].firstMatch
    XCTAssertTrue(card.waitUntilSettled(), "the Today card stops moving", file: file, line: line)
  }

  func assertEarningsPageVisible(
    timeout: TimeInterval,
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let selected = buttons.matching(identifier: "today-card-dot-earnings")
      .matching(NSPredicate(format: "selected == true")).firstMatch
    XCTAssertTrue(selected.waitForExistence(timeout: timeout), message, file: file, line: line)
    // A selected dot alone can coexist with an off-screen amount during restoration.
    XCTAssertTrue(staticTexts["earnings-today"].isHittable, message, file: file, line: line)
  }
}
