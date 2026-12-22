import XCTest

/// TAM-179: "Load earlier messages" at the top of a long chat loads the page before the oldest message shown (demo
/// host, `-TamokDemoLongTranscript`: the chat opens with its newest 40 entries).
@MainActor
final class TranscriptLoadEarlierUITests: TimedUITestCase {
  func testLoadEarlierShowsOlderMessages() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokDemoLongTranscript", "demo-notes"] + InboxLaunch.reset
    app.launch()
    InboxUITestNavigation.openSession(app, "demo-notes")

    let transcript = app.scrollViews["transcript"]
    XCTAssertTrue(transcript.waitForExistence(timeout: 10))
    let control = app.buttons["transcript-load-earlier"]
    ElementReadiness.attempt(12, until: control.isHittable) {
      transcript.swipeDown(velocity: .fast)
    }
    XCTAssertTrue(control.isHittable)
    let prefix = "Earlier note "
    let notes = transcript.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
    let oldest = try XCTUnwrap(notes.allElementsBoundByIndex.compactMap { Int($0.label.dropFirst(prefix.count)) }.min())
    // A demo page holds 40 entries. Its first row is reachable at the top even when a swipe skips the middle.
    let firstOnPage = notes.matching(NSPredicate(format: "label == %@", prefix + String(oldest - 40))).firstMatch
    XCTAssertFalse(firstOnPage.exists)
    control.tap()
    ElementReadiness.attempt(8, until: firstOnPage.waitForExistence(timeout: 1)) {
      transcript.swipeDown(velocity: .fast)
    }
    XCTAssertTrue(firstOnPage.waitForExistence(timeout: 5), "the first entry of the requested page is shown")
  }
}
