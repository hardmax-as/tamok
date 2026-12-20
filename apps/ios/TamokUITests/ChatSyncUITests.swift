import XCTest

/// Verifies the minimalist chat sync indicator: confirms Up to date on load, settles to Live without overlapping
/// the mode switcher, re-checks on tap, and hides on Terminal and Changes.
@MainActor
final class ChatSyncUITests: TimedUITestCase {
  func testSyncIndicatorSettlesToLiveAndRefreshesOnTap() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()

    InboxUITestNavigation.openSession(app, "demo-parser")
    let transcript = element(app, "transcript")
    let picker = element(app, "detail-mode-picker")
    let indicator = element(app, "chat-sync-indicator")
    XCTAssertTrue(transcript.waitForExistence(timeout: 10))
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    XCTAssertTrue(indicator.waitUntilHittable(timeout: 5))

    // Sits cleanly to the right of the centered mode switch (zero extra height).
    XCTAssertGreaterThanOrEqual(
      indicator.frame.minX,
      picker.frame.maxX - 1,
      "the sync pill sits beside the mode switch without overlap"
    )

    // Settles from Up to date (~2 s) to Live.
    XCTAssertTrue(ElementReadiness.wait(timeout: 8) {
      indicator.exists && (indicator.value as? String) == "live"
    }, "the sync indicator settles to live")

    // Tapping the pill checks the host again and confirms Up to date before settling back to Live.
    indicator.tap()
    XCTAssertTrue(ElementReadiness.wait(timeout: 5) {
      guard indicator.exists, let value = indicator.value as? String else { return false }
      return value == "syncing" || value == "up-to-date"
    }, "tapping the sync pill shows syncing or up-to-date feedback")
    XCTAssertTrue(ElementReadiness.wait(timeout: 8) {
      indicator.exists && (indicator.value as? String) == "up-to-date"
    }, "manual sync confirms up-to-date")
    XCTAssertTrue(ElementReadiness.wait(timeout: 8) {
      indicator.exists && (indicator.value as? String) == "live"
    }, "manual sync settles back to live")

    // Hidden on Terminal and Changes, restored on Chat.
    picker.buttons["Terminal"].tapWhenReady()
    XCTAssertTrue(indicator.waitForNonExistence(timeout: 5))
    picker.buttons["Changes"].tapWhenReady()
    XCTAssertFalse(indicator.exists)
    picker.buttons["Chat"].tapWhenReady()
    XCTAssertTrue(indicator.waitForExistence(timeout: 5))
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
