import XCTest

/// The session header against the demo host (TAM-170, TAM-150): it floats over Chat, Terminal and Changes with the
/// native soft scroll edge instead of a solid band, the session state rides on the agent mark, and the panes
/// switch from a small glass capsule. "Refactor the config parser" (demo-parser) is the working Codex session.
@MainActor
final class SessionHeaderUITests: TimedUITestCase {
  func testScrollingChatMinimizesTheSwitcherAndScrollUpOrTapExpandsIt() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    let chat = element(app, "transcript")
    let picker = element(app, "detail-mode-picker")
    let compact = app.buttons["detail-mode-compact"]
    let title = element(app, "session-view-menu")
    let composer = element(app, "composer-field")
    XCTAssertTrue(chat.waitForExistence(timeout: 10))
    // Chat opens at the newest message. Read back to the top before scrolling toward newer messages.
    chat.swipeDown()
    chat.swipeDown()
    XCTAssertTrue(picker.buttons["Terminal"].isHittable)
    let titleFrame = title.frame
    let composerFrame = composer.frame
    let expandedWidth = picker.frame.width

    let middle = chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
    func drag(_ points: CGFloat) {
      middle.press(
        forDuration: 0.05,
        thenDragTo: middle.withOffset(CGVector(dx: 0, dy: points)),
        withVelocity: .slow,
        thenHoldForDuration: 0.25
      )
    }
    drag(-170)
    XCTAssertTrue(compact.waitUntilHittable(timeout: 5))
    XCTAssertEqual(compact.label, "Chat")
    XCTAssertLessThan(compact.frame.width, expandedWidth)
    XCTAssertEqual(title.frame, titleFrame)
    XCTAssertEqual(composer.frame, composerFrame)

    drag(80)
    XCTAssertTrue(picker.buttons["Changes"].waitUntilHittable(timeout: 5))
    drag(-80)
    compact.tapWhenReady()
    XCTAssertEqual(title.value as? String, "Chat")
    picker.buttons["Terminal"].tapWhenReady()
    XCTAssertEqual(title.value as? String, "Terminal")
  }

  func testScrollingAChangesDiffMinimizesItsSwitcher() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-auth")
    app.buttons["Changes"].tapWhenReady()
    app.buttons["Whole PR"].firstMatch.tapWhenReady()
    let diff = element(app, "branch-diff")
    XCTAssertTrue(diff.waitForExistence(timeout: 10))
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
    start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -180)))
    let compact = app.buttons["detail-mode-compact"]
    XCTAssertTrue(compact.waitUntilHittable(timeout: 5))
    XCTAssertEqual(compact.label, "Changes")
  }

  func testPanesScrollUnderTheHeader() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    let picker = element(app, "detail-mode-picker")
    let menu = element(app, "session-view-menu")
    let transcript = element(app, "transcript")
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    XCTAssertTrue(transcript.waitForExistence(timeout: 10))
    // Each pane runs on under the floating header instead of starting below a band.
    XCTAssertLessThan(transcript.frame.minY, picker.frame.minY, "the transcript runs under the header")
    XCTAssertLessThan(picker.frame.width, app.frame.width / 2.5, "the switch is a small capsule")
    let status = element(app, "session-status")
    XCTAssertEqual(status.label, "Working")
    XCTAssertTrue(menu.frame.contains(CGPoint(x: status.frame.midX, y: status.frame.midY)), "the state is on the mark")
    XCTAssertTrue(menu.label.contains("Working"), "VoiceOver hears the state on the title capsule")

    picker.buttons["Terminal"].tap()
    let screen = element(app, "terminal-screen")
    XCTAssertTrue(screen.waitForExistence(timeout: 10))
    XCTAssertLessThan(screen.frame.minY, picker.frame.minY, "the terminal runs under the header")
    XCTAssertEqual(menu.value as? String, "Terminal")

    // "Fix login redirect loop" (demo-auth) has a dirty worktree and waits on a permission: the Changes pane under
    // the header, with the approval banner as a glass card and a steady needs-you ring.
    app.navigationBars.buttons.element(boundBy: 0).tap()
    InboxUITestNavigation.openSession(app, "demo-auth")
    XCTAssertEqual(status.label, "Needs approval")
    picker.buttons["Changes"].tap()
    let changes = element(app, "changes-view")
    XCTAssertTrue(changes.waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "approval-banner").exists)
  }

  private func launch() -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    return app
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
