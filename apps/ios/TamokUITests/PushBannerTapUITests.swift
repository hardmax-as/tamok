import XCTest

/// Taps a real notification banner delivered by `xcrun simctl push`. XCUITest cannot send a push itself,
/// so this runs only when a script delivers pushes in parallel (`scripts/test-push-tap`, which sets
/// `TEST_RUNNER_TAMOK_PUSH_TAP=1`); otherwise it is skipped.
///
/// Regression test for the crash in TestFlight 2611272143: the `async` `didReceive` delegate method made
/// Swift call UIKit's completion handler off the main thread, and UIKit aborted the app on every tap.
@MainActor
final class PushBannerTapUITests: TimedUITestCase {
  func testTappingABannerOpensTheSessionWithoutCrashing() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["TAMOK_PUSH_TAP"] == "1", "needs scripts/test-push-tap")
    continueAfterFailure = false
    let host = try XCTUnwrap(FixtureHost.fromEnvironment())
    let app = XCUIApplication()
    app.launchArguments = InboxLaunch.reset + [
      "-TamokDemo", "NO", "-TamokE2EHost", host.baseURL.absoluteString, "-TamokE2EPairingCode", host.code,
      "-TamokShowPushExplanation", "YES",
    ]
    app.launch()

    // Ask for notification permission through the app's own explanation, then allow it.
    let allow = app.descendants(matching: .any)["push-explanation-allow"].firstMatch
    XCTAssertTrue(allow.waitForExistence(timeout: 15))
    allow.tap()
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let systemAlert = springboard.alerts.firstMatch
    if systemAlert.waitForExistence(timeout: 10) {
      let allowButton = systemAlert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Allow'")).firstMatch
      (allowButton.exists ? allowButton : systemAlert.buttons.element(boundBy: 1)).tap()
    } else {
      attach(springboard, "no-permission-alert")
    }

    // In the background, wait for the banner the script keeps sending, and tap it.
    XCTAssertTrue(app.buttons["session-fixture:tests"].waitForExistence(timeout: 15))
    XCUIDevice.shared.press(.home)
    let banner = springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch
    if !banner.waitForExistence(timeout: 60) {
      attach(springboard, "no-banner")
      XCTFail("no banner arrived")
    }
    banner.tap()

    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the app did not come to the foreground")
    let session = app.staticTexts["The checkout test fails about one run in five. Find out why."]
    XCTAssertTrue(session.waitForExistence(timeout: 15), "the session did not open")
    sleep(2)
    XCTAssertEqual(app.state, .runningForeground, "the app died after the tap")
  }

  private func attach(_ app: XCUIApplication, _ name: String) {
    let tree = XCTAttachment(string: app.debugDescription)
    tree.name = name
    tree.lifetime = .keepAlways
    add(tree)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }
}
