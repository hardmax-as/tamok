import XCTest

/// Archive a finished session from the inbox row's menu on the demo host. The sheet names the session, its machine
/// and folder before the tap and says the terminal stays open; the phone offers no way to end a terminal, and a
/// working row offers no Archive.
@MainActor
final class InboxArchiveUITests: TimedUITestCase {
  func testArchiveNamesTheSessionAndMovesItToParked() {
    let app = launch()
    open(menuOf: "session-demo-notes", in: app)
    XCTAssertFalse(app.buttons["Close…"].exists, "the phone never offers to close a terminal")
    element(app, "archive-action").tapWhenReady()
    let title = element(app, "archive-session-title")
    XCTAssertTrue(title.waitForExistence(timeout: ElementReadiness.timeout), "Archive… opens the sheet")
    // Each row reads as "<label>, <value>".
    XCTAssertTrue(title.label.contains("Write release notes"), title.label)
    XCTAssertTrue(element(app, "archive-session-machine").label.contains("Mac"))
    XCTAssertTrue(element(app, "archive-session-folder").label.contains("/Users/demo/dev/docs"))
    XCTAssertTrue(element(app, "archive-footer").label.contains("The terminal stays open"))
    XCTAssertFalse(element(app, "close-terminal").exists)

    let archive = element(app, "archive-confirm")
    archive.tapWhenReady()
    XCTAssertTrue(archive.waitForNonExistence(timeout: 30), "the sheet closes once the host archived it")
    let group = element(app, "group-parked")
    XCTAssertTrue(InboxUITestNavigation.reveal(group, in: app, startingWith: .towardLater), "archived under Parked")
  }

  func testResetRestoresTheDemoHostAndInboxPreferences() {
    let app = launch()
    let picker = app.otherElements["inbox-mode-picker"]
    let folders = picker.buttons["Folders"]
    folders.tapWhenReady()
    XCTAssertTrue(folders.waitUntil("selected == YES"), "Folders was selected before resetting")
    open(menuOf: "session-demo-notes", in: app)
    element(app, "archive-action").tapWhenReady()
    element(app, "archive-confirm").tapWhenReady()
    let parked = element(app, "group-parked")
    XCTAssertTrue(InboxUITestNavigation.reveal(parked, in: app, startingWith: .towardLater))

    XCTAssertTrue(ReusableDemo.reset(), "the running process acknowledged a new demo")
    XCTAssertTrue(picker.buttons["Status"].waitUntil("selected == YES"))
    XCTAssertTrue(InboxUITestNavigation.reveal(element(app, "session-demo-notes"), in: app, startingWith: .towardLater))
    XCTAssertFalse(parked.exists)
  }

  func testAWorkingRowOffersNoArchive() {
    let app = launch()
    open(menuOf: "session-demo-parser", in: app)
    XCTAssertTrue(app.buttons["Pin"].waitForExistence(timeout: 5))
    XCTAssertFalse(element(app, "archive-action").exists, "Archive is for a finished session")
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

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
