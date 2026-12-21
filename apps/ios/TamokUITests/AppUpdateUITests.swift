import XCTest

/// `-TamokUpdateNotice` shows each state without asking anyone: the quiet line the user can close, and a required
/// update that blocks sending while everything stays readable.
@MainActor
final class AppUpdateUITests: TimedUITestCase {
  func testTheLineClosesAndARequiredUpdateBlocksOnlyWriting() {
    continueAfterFailure = false
    var app = launch("available")
    XCTAssertTrue(element(app, "app-update-line").waitForExistence(timeout: 10))
    screenshot(app, "update-available")
    element(app, "app-update-dismiss").tapWhenReady()
    XCTAssertTrue(element(app, "app-update-line").waitForNonExistence(timeout: 5))
    app.terminate()

    app = launch("required")
    XCTAssertTrue(element(app, "app-update-line").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "app-update-open").exists)
    XCTAssertFalse(element(app, "app-update-dismiss").exists, "a required update has no close button")
    screenshot(app, "update-required-inbox")

    InboxUITestNavigation.openSession(app, "demo-parser")
    XCTAssertTrue(element(app, "update-required").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "update-required-open").waitUntilHittable())
    XCTAssertFalse(element(app, "composer-field").exists)
    XCTAssertTrue(element(app, "transcript").exists)
    screenshot(app, "update-required-chat")

    // A session that waits for approval and has changes: both can be read, and neither answered nor committed.
    app.navigationBars.buttons.element(boundBy: 0).tapWhenReady()
    InboxUITestNavigation.openSession(app, "demo-auth")
    XCTAssertTrue(element(app, "approval-unavailable").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "update-required").exists)
    XCTAssertFalse(element(app, "approval-allow").exists)
    element(app, "detail-mode-picker").buttons["Changes"].tapWhenReady()
    XCTAssertTrue(element(app, "changes-branch").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "update-required").waitForExistence(timeout: 5))
    XCTAssertFalse(element(app, "commit-button").exists)
  }

  private func launch(_ state: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokUpdateNotice", state] + InboxLaunch.reset
    if let appearance = ProcessInfo.processInfo.environment["TAMOK_APPEARANCE"] {
      app.launchArguments += ["-TamokAppearance", appearance]
    }
    app.launch()
    return app
  }

  private func screenshot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
