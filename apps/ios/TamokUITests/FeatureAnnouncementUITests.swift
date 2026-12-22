import XCTest

@MainActor
final class FeatureAnnouncementUITests: TimedUITestCase {
  func testOpenBundledNotesWithAutomaticAnnouncementsOff() {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-suppressFeatureAnnouncements", "YES"] + InboxLaunch.disablePush
    app.launch()
    let settings = app.buttons["settings-button"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.tap()
    let notes = app.buttons["announcements-open"]
    ElementReadiness.attempt(8, until: notes.isHittable) {
      app.swipeUp()
    }
    XCTAssertTrue(notes.isHittable)
    notes.tap()
    XCTAssertTrue(app.staticTexts["Pick up a saved conversation"].waitForExistence(timeout: 5))
    app.buttons["Resume in New Terminal"].tapWhenReady()
    XCTAssertTrue(app.buttons["Replay preview"].waitForExistence(timeout: 5))
    app.buttons["Close"].tapWhenReady()
    XCTAssertTrue(notes.waitForExistence(timeout: 5))
  }
}
