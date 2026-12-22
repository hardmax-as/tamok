import XCTest

/// The Start sheet's permission modes and suggestions on the demo host. A suggestion only fills the brief, the command
/// preview shows the chosen mode's flags, and nothing starts before the Start tap.
@MainActor
final class StartSheetExtrasUITests: TimedUITestCase {
  func testASuggestionFillsTheBriefAndAModeShowsItsFlagsBeforeStart() {
    continueAfterFailure = false
    let app = XCUIApplication()
    // A start in an earlier test remembers its model (FixtureHostStartE2EUITests chooses opus); on the demo host,
    // which offers no models, that hides the Permissions picker behind "unavailable on this host".
    app.launchArguments = ["-TamokDemo", "YES", "-TamokResetStartSettings", "YES"] + InboxLaunch.reset
    app.launch()
    let picker = app.otherElements["inbox-mode-picker"]
    XCTAssertTrue(picker.waitForExistence(timeout: 15))
    picker.buttons["Folders"].tap()
    let start = element(app, "idle-start-/Users/demo/dev/infra")
    XCTAssertTrue(InboxUITestNavigation.reveal(start, in: app, startingWith: .towardLater))
    start.tap()

    XCTAssertTrue(element(app, "start-sheet").waitForExistence(timeout: 10))
    // The form loads its rows lazily, in order: Launch settings, Brief, the command, Start. The test only moves down
    // the form, waiting for each row before the next swipe. A swipe down at the top would dismiss the sheet.
    let permissions = element(app, "start-permission")
    let found = scroll(to: permissions, in: app)
    XCTAssertFalse(app.buttons["Use CLI defaults"].exists, "remembered launch settings from another test")
    XCTAssertTrue(found, "the host lists permission modes")
    permissions.tap()
    let plan = app.buttons["Plan first, no edits"].firstMatch
    XCTAssertTrue(plan.waitForExistence(timeout: 5))
    plan.tapWhenReady()

    let suggestion = element(app, "start-suggestion-0")
    XCTAssertTrue(scroll(to: suggestion, in: app), "an empty brief shows suggestions")
    let text = suggestion.label
    suggestion.tap()
    let brief = element(app, "start-brief")
    XCTAssertTrue(brief.waitForExistence(timeout: 5))
    XCTAssertEqual(brief.value as? String, text, "the suggestion became the brief")
    XCTAssertTrue(element(app, "start-suggestion-0").waitForNonExistence(timeout: 5), "only under an empty brief")

    let command = element(app, "start-command")
    XCTAssertTrue(scroll(to: command, in: app))
    XCTAssertTrue(command.label.hasPrefix("claude --permission-mode plan"), command.label)
    XCTAssertTrue(element(app, "start-sheet").exists, "nothing started before the tap")
    let confirm = element(app, "start-confirm")
    XCTAssertTrue(scroll(to: confirm, in: app))
    confirm.tap()
    XCTAssertTrue(element(app, "start-sheet").waitForNonExistence(timeout: 15), "the demo started it")
  }

  /// Slow upward swipes until `target` is on screen, waiting for the lazy form to load each time.
  private func scroll(to target: XCUIElement, in app: XCUIApplication) -> Bool {
    for _ in 0 ..< 8 {
      if target.waitForExistence(timeout: 3), target.isHittable {
        return true
      }
      element(app, "start-sheet").swipeUp(velocity: .slow)
    }
    return target.waitForExistence(timeout: 3) && target.isHittable
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
