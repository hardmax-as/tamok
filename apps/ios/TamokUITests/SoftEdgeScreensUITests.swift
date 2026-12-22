import XCTest

/// Every scrollable screen runs its content under the bars with the native soft scroll edge and no opaque bar
/// (TAM-170, `SoftScrollEdges`). Each test opens screens of the demo host, scrolls them a little so content sits
/// under the bar, and attaches a screenshot per screen for review.
@MainActor
final class SoftEdgeScreensUITests: TimedUITestCase {
  /// The inbox with the Today card, by status and by folder.
  func testInboxByStatusAndByFolder() {
    let app = launch()
    let inbox = element(app, "inbox")
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    // The mode picker scrolls away with the content: pick Folders first, from the top.
    app.otherElements["inbox-mode-picker"].buttons["Folders"].tapWhenReady()
    inbox.swipeUp(velocity: .slow)
    shot(app, "edge-inbox-folders")
    inbox.swipeDown(velocity: .fast)
    inbox.swipeDown(velocity: .fast)
    app.otherElements["inbox-mode-picker"].buttons["Status"].tapWhenReady()
    inbox.swipeUp(velocity: .slow)
    XCTAssertTrue(element(app, "inbox-header-compact").waitForExistence(timeout: 5))
    shot(app, "edge-inbox")
  }

  func testSettingsHostSettingsAndOnboarding() {
    let app = launch()
    element(app, "settings-button").tapWhenReady()
    XCTAssertTrue(element(app, "settings-done").waitForExistence(timeout: 5))
    let form = app.collectionViews.firstMatch
    form.swipeUp(velocity: .slow)
    shot(app, "edge-settings")
    form.swipeDown(velocity: .slow)
    element(app, "settings-host-demo-mbp").tapWhenReady()
    XCTAssertTrue(element(app, "settings-host-name").waitForExistence(timeout: 5))
    let hostSettings = element(app, "host-settings-demo-mbp")
    XCTAssertTrue(hostSettings.waitForExistence(timeout: 10))
    hostSettings.swipeUp(velocity: .slow)
    shot(app, "edge-host-settings")
    // The machine screen's own back button: the inbox's bar under the sheet has buttons too.
    app.navigationBars["Robin's MacBook Pro"].buttons.element(boundBy: 0).tap()
    XCTAssertTrue(hostSettings.waitForNonExistence(timeout: 5))
    let show = element(app, "settings-show-onboarding")
    ElementReadiness.attempt(6, until: show.waitUntilHittable(timeout: 2)) {
      form.swipeUp(velocity: .slow)
    }
    show.tap()
    XCTAssertTrue(element(app, "onboarding-welcome").waitForExistence(timeout: 5))
    shot(app, "edge-onboarding")
  }

  func testMachinesAndStartSheetWithTemplates() {
    let app = launch()
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    element(app, "connection-pills").tapWhenReady()
    XCTAssertTrue(element(app, "connection-sheet-done").waitForExistence(timeout: 5))
    shot(app, "edge-machines")
    element(app, "connection-sheet-done").tap()
    app.otherElements["inbox-mode-picker"].buttons["Folders"].tapWhenReady()
    let start = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "idle-start-/")).firstMatch
    ElementReadiness.attempt(8, until: start.waitUntilHittable(timeout: 3)) {
      element(app, "inbox").swipeUp()
    }
    start.tap()
    let sheet = element(app, "start-sheet")
    XCTAssertTrue(sheet.waitUntilSettled())
    app.collectionViews.firstMatch.swipeUp(velocity: .slow)
    shot(app, "edge-start-sheet")
    element(app, "start-templates").tapWhenReady()
    XCTAssertTrue(element(app, "templates-cancel").waitForExistence(timeout: 5))
    shot(app, "edge-templates")
  }

  func testPullRequestDiffModelPickerAndSubagents() {
    let app = launch()
    let badge = element(app, "pr-demo-auth")
    XCTAssertTrue(badge.waitForExistence(timeout: 15))
    badge.tapWhenReady()
    let sheet = element(app, "pr-sheet")
    XCTAssertTrue(sheet.waitForExistence(timeout: 5))
    sheet.swipeUp(velocity: .slow)
    shot(app, "edge-pull-request")
    app.buttons["Done"].firstMatch.tapWhenReady()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))

    InboxUITestNavigation.openSession(app, "demo-auth")
    element(app, "detail-mode-picker").buttons["Changes"].tap()
    element(app, "changes-file-src/auth/redirect.ts").tapWhenReady()
    let diff = element(app, "diff-view")
    XCTAssertTrue(diff.waitForExistence(timeout: 10))
    diff.swipeUp(velocity: .slow)
    shot(app, "edge-diff")
    app.navigationBars.buttons.element(boundBy: 0).tap()

    // "Write release notes" (demo-notes) has no pending approval (so the composer shows its model chip)
    // and twelve subagents, reached from the title menu.
    app.navigationBars.buttons.element(boundBy: 0).tapWhenReady()
    InboxUITestNavigation.openSession(app, "demo-notes")
    element(app, "session-model-chip").tapWhenReady()
    let modelSetting = element(app, "model-setting")
    XCTAssertTrue(modelSetting.waitForExistence(timeout: 5))
    shot(app, "edge-model-picker")
    app.buttons["Done"].firstMatch.tapWhenReady()
    XCTAssertTrue(modelSetting.waitForNonExistence(timeout: 5))
    element(app, "session-view-menu").tapWhenReady()
    element(app, "session-subagents-menu").tapWhenReady()
    let browser = element(app, "subagents-browser")
    XCTAssertTrue(browser.waitForExistence(timeout: 5))
    browser.swipeUp(velocity: .slow)
    shot(app, "edge-subagents")
  }

  private func launch() -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokAppearance", "light"] + InboxLaunch.reset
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
