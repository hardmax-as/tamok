import XCTest

/// TAM-184: a message waiting in a working Claude session's queue (demo host, `-TamokDemoQueued`) shows Send now. The
/// tap asks first; the confirmation hands the message to the agent, and the bubble becomes an ordinary message.
@MainActor
final class SendNowUITests: TimedUITestCase {
  func testSendNowAsksThenDeliversTheQueuedMessageOnce() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokDemoQueued", "demo-notes"] + InboxLaunch.reset
    app.launch()
    InboxUITestNavigation.openSession(app, "demo-notes")

    let sendNow = app.buttons["transcript-send-now"]
    XCTAssertTrue(sendNow.waitForExistence(timeout: 10), "the waiting message offers Send now")
    let queuedText = "Also list the breaking changes first."
    XCTAssertTrue(app.staticTexts[queuedText].exists)

    sendNow.tap()
    let alert = app.alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 5), "Send now asks first")
    XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", queuedText)).firstMatch.exists)
    alert.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(sendNow.waitForExistence(timeout: 5), "cancelled: the message still waits")

    sendNow.tap()
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["send-now-confirm"].firstMatch.tapWhenReady()

    let gone = NSPredicate(format: "exists == false")
    expectation(for: gone, evaluatedWith: app.descendants(matching: .any)["transcript-queued"])
    waitForExpectations(timeout: 10)
    XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", queuedText)).count, 1, "sent once")
    XCTAssertTrue(app.staticTexts["Breaking changes now come first in the notes."].waitForExistence(timeout: 10))
  }
}
