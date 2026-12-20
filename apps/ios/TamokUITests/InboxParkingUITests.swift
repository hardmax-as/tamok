import XCTest

/// Park, snooze and unpark from the inbox row's context menu on the demo host (TAM-138). A parked row moves into the
/// collapsed Parked group at the end; a row whose agent needs the user offers no parking.
@MainActor
final class InboxParkingUITests: TimedUITestCase {
  func testParkMovesTheRowIntoTheParkedGroupAndUnparkBringsItBack() {
    let app = launch()
    open(menuOf: "session-demo-notes", in: app)
    app.buttons["Park"].tapWhenReady()
    let row = element(app, "session-demo-notes")
    XCTAssertTrue(row.waitForNonExistence(timeout: 60), "the host moved the row out of its original group")

    let group = element(app, "group-parked")
    XCTAssertTrue(InboxUITestNavigation.reveal(group, in: app, startingWith: .towardLater))
    XCTAssertEqual(group.value as? String, "Collapsed", "the Parked group starts collapsed")
    group.tap()
    let caption = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "parking-")).firstMatch
    XCTAssertTrue(caption.waitForExistence(timeout: 60))
    XCTAssertEqual(caption.label, "Parked")

    open(menuOf: "session-demo-notes", in: app)
    app.buttons["Unpark"].tapWhenReady()
    XCTAssertTrue(group.waitForNonExistence(timeout: 60), "unparking the only parked row removes the group")
    XCTAssertTrue(InboxUITestNavigation.reveal(row, in: app, startingWith: .towardHeader))
  }

  func testSnoozeLaterTodayAndAChosenTime() {
    let app = launch()
    open(menuOf: "session-demo-notes", in: app)
    tap(openSnooze(showing: "Later Today", in: app), "Later Today")
    let group = element(app, "group-parked")
    XCTAssertTrue(InboxUITestNavigation.reveal(group, in: app, startingWith: .towardLater))
    group.tap()
    let notesCaption = app.staticTexts["parking-demo-mbp/demo-notes"]
    XCTAssertTrue(InboxUITestNavigation.reveal(notesCaption, in: app, startingWith: .towardLater))
    XCTAssertTrue(notesCaption.waitUntil("exists == YES AND label BEGINSWITH %@", "Snoozed until"))

    open(menuOf: "session-demo-ci", in: app)
    tap(openSnooze(showing: "Choose Time…", in: app), "Choose Time…")
    let confirm = element(app, "snooze-confirm")
    confirm.tapWhenReady()
    XCTAssertTrue(confirm.waitForNonExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(InboxUITestNavigation.reveal(group, in: app, startingWith: .towardLater))
    XCTAssertTrue(group.waitUntil("label CONTAINS %@", "2 agents"), "both snoozed rows are in the Parked group")
    let ciCaption = app.staticTexts["parking-demo-mbp/demo-ci"]
    XCTAssertTrue(InboxUITestNavigation.reveal(ciCaption, in: app, startingWith: .towardLater))
    XCTAssertTrue(ciCaption.waitUntil("exists == YES AND label BEGINSWITH %@", "Snoozed until"))
  }

  func testARowThatNeedsTheUserOffersNoParking() {
    let app = launch()
    open(menuOf: "session-demo-auth", in: app)
    XCTAssertTrue(app.buttons["Pin"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Park"].exists)
    XCTAssertFalse(app.buttons["Snooze"].exists)
  }

  private func launch() -> XCUIApplication {
    continueAfterFailure = false
    return ReusableDemo.launch()
  }

  private func open(menuOf identifier: String, in app: XCUIApplication) {
    let row = element(app, identifier)
    XCTAssertTrue(InboxUITestNavigation.reveal(row, in: app, startingWith: .towardLater))
    XCTAssertTrue(row.isHittable, "\(identifier) should be hittable after scrolling")
    row.press(forDuration: 1.0)
  }

  /// Opens the row menu's Snooze submenu and returns its `item`. A tap that lands while the menu is still animating in
  /// can be dropped, leaving the menu at its first level, so Snooze is tapped again until the item appears.
  private func openSnooze(showing item: String, in app: XCUIApplication) -> XCUIElement {
    let snooze = element(app, "snooze-menu")
    let choice = app.buttons[item]
    for _ in 0 ..< 3 {
      if !choice.exists, snooze.waitUntilHittable() {
        snooze.tap()
      }
      if choice.waitForExistence(timeout: 10) {
        break
      }
    }
    return choice
  }

  private func tap(_ button: XCUIElement, _ name: String) {
    XCTAssertTrue(button.waitForExistence(timeout: ElementReadiness.timeout), "\(name) should be in the menu")
    button.tapWhenReady()
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
