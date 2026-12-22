import CryptoKit
import XCTest

/// Push in the app without APNs: XCUITest cannot receive a real push, so a Debug-only launch argument
/// (`-TamokSimulatedPushSession <PushReference>`) feeds the same code path a tapped notification takes on
/// a cold launch. `scripts/sim-push` covers delivery with `xcrun simctl push`.
@MainActor
final class PushUITests: TimedUITestCase {
  func testTappedPushOpensItsSessionOnColdLaunch() {
    let app = launch(["-TamokSimulatedPushSession", Self.reference("demo-cache")])
    XCTAssertTrue(element(app, "approval-choice-1").waitForExistence(timeout: 15), "the session did not open")
    XCTAssertTrue(element(app, "session-status").exists)
    shot(app, "20-push-opened-session")
    // The push into the session can still be animating, and a tap on Back then is lost.
    app.navigationBars.buttons.element(boundBy: 0).tapWhenReady()
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 5))
  }

  func testPushForAnUnknownSessionShowsTheInbox() {
    let app = launch(["-TamokSimulatedPushSession", Self.reference("gone-session")])
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    // The router gives up after 5 s and stays on the inbox.
    sleep(6)
    XCTAssertFalse(element(app, "session-status").exists)
    XCTAssertTrue(element(app, "inbox").exists)
  }

  func testPermissionExplanationSaysWhatANotificationContains() {
    let app = launch(["-TamokShowPushExplanation", "YES"])
    XCTAssertTrue(element(app, "push-explanation").waitForExistence(timeout: 15))
    XCTAssertEqual(
      element(app, "push-explanation-text").label,
      "Tamok tells you when an agent needs you. The notification says only which agent and which Mac."
    )
    XCTAssertTrue(element(app, "push-explanation-allow").exists)
    shot(app, "21-push-explanation")
    element(app, "push-explanation-not-now").tap()
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 5))
    XCTAssertFalse(element(app, "push-explanation").exists)
  }

  // MARK: - Helpers

  /// `PushReference.forSession`: the first 32 hex characters of SHA-256 over the session id.
  static func reference(_ sessionId: String) -> String {
    String(SHA256.hash(data: Data(sessionId.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32))
  }

  private func launch(_ extra: [String]) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset + extra
    app.launch()
    return app
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
