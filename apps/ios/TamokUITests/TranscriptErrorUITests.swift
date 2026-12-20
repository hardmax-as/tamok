import XCTest

/// TAM-179: when the host says a conversation cannot be loaded, the chat shows that with Retry instead of
/// "Loading transcript…" forever, and Retry brings the conversation (demo host, `-TamokDemoTranscriptError`).
@MainActor
final class TranscriptErrorUITests: TimedUITestCase {
  func testAnUnavailableTranscriptShowsTheErrorAndRetryLoadsIt() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokDemoTranscriptError", "demo-notes"] + InboxLaunch.reset
    app.launch()
    InboxUITestNavigation.openSession(app, "demo-notes")

    let error = app.descendants(matching: .any)["transcript-error"].firstMatch
    XCTAssertTrue(error.waitForExistence(timeout: 10), "the host's error replaces the loading state")
    XCTAssertFalse(app.descendants(matching: .any)["transcript-empty"].firstMatch.exists)

    let retry = app.buttons["transcript-retry"]
    XCTAssertTrue(retry.waitForExistence(timeout: 5))
    retry.tap()
    XCTAssertTrue(app.scrollViews["transcript"].waitForExistence(timeout: 10), "Retry loads the conversation")
    XCTAssertFalse(error.exists)
  }
}
