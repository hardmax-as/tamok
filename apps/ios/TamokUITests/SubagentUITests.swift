import XCTest

/// Subagents against the demo host: active and failed work comes before six-hour-old finished history.
/// The section starts collapsed, and old history remains reachable from the session menu (TAM-58).
/// Opening any subagent shows its transcript read-only.
@MainActor
final class SubagentUITests: TimedUITestCase {
  static let running = "019d5a10-0000-7000-8000-000000000001"
  static let failed = "019d5a10-0000-7000-8000-000000000003"

  func testParentRowSessionSectionAndReadOnlyTranscript() {
    let app = launch()
    let row = element(app, "session-demo-parser")
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    for _ in 0 ..< 6 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    let badge = element(app, "subagents-demo-parser")
    XCTAssertTrue(badge.waitForExistence(timeout: 5), "the parent row shows its running subagents")
    XCTAssertEqual(badge.label, "2 subagents running")
    XCTAssertFalse(element(app, "subagents-demo-auth").exists, "a session without subagents has no badge")
    shot(app, "40-inbox-subagent-badge")
    let card = XCTAttachment(screenshot: row.screenshot())
    card.name = "40b-parent-row"
    card.lifetime = .keepAlways
    add(card)

    row.tap()
    let toggle = element(app, "subagents-toggle")
    XCTAssertTrue(toggle.waitForExistence(timeout: 10), "the session view has a subagents section")
    XCTAssertEqual(toggle.label, "12 subagents · 2 running · 2 failed · 8 done")
    XCTAssertEqual(toggle.value as? String, "Collapsed")
    XCTAssertFalse(element(app, "subagents-list").exists)
    shot(app, "41a-session-subagents-collapsed-light")
    toggle.tap()
    let runningRow = element(app, "subagent-\(Self.running)")
    XCTAssertTrue(runningRow.waitForExistence(timeout: 5))
    XCTAssertEqual(runningRow.label, "Boole · parser_tests, $ swift test --filter ConfigParserTests")
    XCTAssertEqual(runningRow.value as? String, "Running")
    XCTAssertEqual(element(app, "subagent-\(Self.failed)").value as? String, "Failed")
    shot(app, "41-session-subagents")

    runningRow.tap()
    let prompt = "Write tests for the new ConfigParser: empty files, comments and duplicate keys."
    XCTAssertTrue(app.staticTexts[prompt].waitForExistence(timeout: 10), "the subagent's transcript loads")
    XCTAssertTrue(element(app, "subagent-read-only").exists)
    XCTAssertEqual(element(app, "subagent-status").label, "Running")
    XCTAssertFalse(element(app, "composer-field").exists, "a subagent is read-only: no composer")
    XCTAssertFalse(element(app, "composer-send").exists)
    shot(app, "42-subagent-transcript")

    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(toggle.waitForExistence(timeout: 5), "back returns to the parent session")
    toggle.tap()
    XCTAssertTrue(runningRow.waitForNonExistence(timeout: 5), "the section folds away")
    XCTAssertEqual(toggle.value as? String, "Collapsed")
    shot(app, "43-session-subagents-collapsed")
  }

  func testOpeningAFailedSubagentShowsItsFailure() {
    let app = launch()
    let row = element(app, "session-demo-parser")
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    for _ in 0 ..< 6 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    row.tapWhenReady()
    element(app, "subagents-toggle").tapWhenReady()
    element(app, "subagent-\(Self.failed)").tap()
    XCTAssertTrue(app.staticTexts["The benchmark target does not build on this branch: parser-bench was removed."]
      .waitForExistence(timeout: 10))
    XCTAssertEqual(element(app, "subagent-status").label, "Failed")
  }

  func testOldFinishedSubagentsWaitBehindTheRunningList() {
    let app = launch()
    openSession(app, "demo-parser")
    let toggle = element(app, "subagents-toggle")
    XCTAssertTrue(toggle.waitForExistence(timeout: 10))
    XCTAssertEqual(toggle.value as? String, "Collapsed")
    XCTAssertLessThanOrEqual(toggle.frame.height, 48, "collapsed subagents occupy one line")
    XCTAssertFalse(element(app, "subagents-list").exists)
    toggle.tap()
    let running = element(app, "subagent-\(Self.running)")
    let failed = element(app, "subagent-\(Self.failed)")
    XCTAssertTrue(running.waitForExistence(timeout: 5))
    XCTAssertTrue(failed.exists)
    XCTAssertLessThan(running.frame.minY, failed.frame.minY)
    XCTAssertFalse(element(app, "subagent-demo-finished-1").exists)
    let show = element(app, "subagents-show-finished")
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    XCTAssertEqual(show.label, "Show 9 finished")
    shot(app, "46-active-subagents-with-finished-disclosure")
    show.tap()
    let old = element(app, "subagent-demo-finished-1")
    for _ in 0 ..< 5 where !old.isHittable {
      element(app, "subagents-list").swipeUp()
    }
    XCTAssertTrue(old.exists)
    XCTAssertEqual(old.value as? String, "Failed", "a failure older than two hours stays in finished history")
    shot(app, "47-finished-subagents-revealed")
  }

  func testOldFinishedHeaderIsHiddenButHistoryIsReachableFromTheMenu() {
    let app = launch(extra: ["-TamokAppearance", "dark"])
    openSession(app, "demo-notes")
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 10))
    XCTAssertFalse(element(app, "subagents-toggle").exists)
    XCTAssertFalse(element(app, "subagents-list").exists)
    shot(app, "48-old-subagents-header-hidden-dark")
    element(app, "session-view-menu").tap()
    let history = element(app, "session-subagents-menu")
    XCTAssertTrue(history.waitForExistence(timeout: 5))
    XCTAssertEqual(history.label, "Subagents (12)")
    history.tap()
    XCTAssertTrue(element(app, "subagents-browser").waitForExistence(timeout: 5))
    let old = element(app, "subagent-demo-finished-1")
    XCTAssertTrue(old.waitForExistence(timeout: 5))
    shot(app, "49-old-subagents-history-dark")
    old.tap()
    XCTAssertTrue(app.staticTexts["Finished demo check 1."].waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "subagent-read-only").exists)
  }

  private func openSession(_ app: XCUIApplication, _ id: String) {
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    let row = element(app, "session-\(id)")
    for _ in 0 ..< 6 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    row.tap()
  }

  // MARK: - Helpers

  private func launch(extra: [String] = []) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-subagentsExpanded", "YES"] + InboxLaunch.reset + extra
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
