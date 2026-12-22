import XCTest

/// Checks the pinned usage strip, Today disclosure and expanded card interactions in demo mode.
@MainActor
final class TodayLimitsUITests: TimedUITestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  func testTodayAndLimitsPagesShowTheHostsFigures() {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset + ["-TamokAppearance", "dark"]
    app.launch()
    XCTAssertTrue(app.buttons["today-disclosure"].waitForExistence(timeout: 15))
    XCTAssertTrue(element(app, "wordmark").exists, "the inbox title is the wordmark")
    XCTAssertEqual(element(app, "wordmark").label, "Tamok")

    app.expandTodayIfNeeded()
    XCTAssertTrue(element(app, "today-card").waitForExistence(timeout: 5))
    let today = element(app, "today-card-dot-today")
    if today.waitForExistence(timeout: 5), !today.isSelected {
      today.tap()
    }
    let neededYou = element(app, "today-needed-you")
    XCTAssertTrue(neededYou.waitForExistence(timeout: 10))
    // Both demo machines added up (TAM-55): 9 on the laptop, 1 on the Mac mini.
    XCTAssertTrue(waitFor(neededYou, "value == '10 times'"), "the demo machines' figure, not a dash")
    attach(element(app, "today-card").screenshot(), "today-limits-today")

    let strip = element(app, "usage-strip")
    XCTAssertTrue(strip.waitForExistence(timeout: 10), "the usage strip stays visible")
    strip.tap()
    let codex = element(app, "limit-codex:codex:primary")
    XCTAssertTrue(waitFor(codex, "hittable == true"))
    XCTAssertTrue(codex.label.hasPrefix("Codex · weekly"))
    XCTAssertTrue(codex.label.contains("84 %"))
    XCTAssertTrue(element(app, "limit-claude:session").label.contains("unknown"))
    attach(app.screenshot(), "today-limits-details")
    app.navigationBars.buttons["Done"].tap()

    // Collapse with a single tap on the card's own Hide button, then re-expand and collapse via the pulse bar.
    app.buttons["today-card-collapse"].tapWhenReady()
    XCTAssertTrue(app.buttons["today-disclosure"].waitUntil("value BEGINSWITH 'Collapsed.'"))
    XCTAssertFalse(neededYou.exists)

    app.expandTodayIfNeeded()
    XCTAssertTrue(neededYou.waitForExistence(timeout: 10))
    app.buttons["today-disclosure"].tap()
    XCTAssertTrue(app.buttons["today-disclosure"].waitUntil("value BEGINSWITH 'Collapsed.'"))
    XCTAssertFalse(neededYou.exists)
    let collapsed = app.buttons["today-disclosure"].value as? String ?? ""
    XCTAssertTrue(collapsed.contains("agent time"))
    XCTAssertFalse(collapsed.contains("answers"))
    XCTAssertTrue(collapsed.contains("kroner"))
    element(app, "inbox").swipeUp()
    XCTAssertTrue(element(app, "inbox-usage-compact").waitForExistence(timeout: 5))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["today-disclosure"].waitForExistence(timeout: 15))
    XCTAssertFalse(neededYou.exists, "the collapsed choice survives relaunch")
  }

  func testSwipeSelectionAndRestorationFollowTheVisiblePage() {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    app.expandTodayIfNeeded()
    let today = element(app, "today-card-dot-today")
    let earnings = element(app, "today-card-dot-earnings")
    XCTAssertTrue(earnings.waitForExistence(timeout: 15))
    today.tap()
    XCTAssertTrue(today.waitUntil("selected == YES"), "the Today page is selected")
    dragPager(app, along: element(app, "today-agent-time"), forward: true)
    app.assertEarningsPageVisible(timeout: 10, "a forward swipe settles on Earnings")
    app.terminate()
    app.launch()
    // The relaunch resets the inbox views, which collapses the card; the page choice is kept.
    app.expandTodayIfNeeded()
    app.assertEarningsPageVisible(timeout: 15, "the visible page and selected dot restore together")
    element(app, "earnings-today").tapWhenReady()
    let client = element(app, "earnings-client-North Studio-NOK")
    XCTAssertTrue(client.waitUntil("value CONTAINS %@", "per hour"))
    // The link sits below the fold in the card's own scroll view. XCTest scrolls it into view on tap.
    let repositories = element(app, "earnings-repositories")
    XCTAssertTrue(repositories.waitForExistence(timeout: 5))
    repositories.tap()
    XCTAssertTrue(app.navigationBars["Time per repo"].waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "earnings-active-harbor").label.contains("North Studio"))
    app.navigationBars.buttons["Done"].tapWhenReady()
    element(app, "earnings-details-done").tapWhenReady()
    app.assertEarningsPageVisible(timeout: 10, "Done restores the front of the card")
    dragPager(app, along: element(app, "earnings-today"), forward: false)
    XCTAssertTrue(waitFor(today, "selected == true"))
    XCTAssertTrue(element(app, "today-agent-time").isHittable)
  }

  /// Drags the pager three quarters of a page and holds, so the page follows the distance and not the speed of a
  /// synthesized flick: `swipeLeft()` on the card once left the pager where it was on a busy CI Mac. The drag runs at
  /// the height of `row`, a line on the visible page, so it starts inside the pager and not on the card's header or
  /// dots.
  private func dragPager(_ app: XCUIApplication, along row: XCUIElement, forward: Bool) {
    let card = element(app, "today-card")
    XCTAssertTrue(card.waitUntilSettled(), "the card holds still")
    XCTAssertTrue(row.waitUntilSettled(), "the page holds still")
    let height = row.frame.midY - card.frame.minY
    let (from, to): (CGFloat, CGFloat) = forward ? (0.9, 0.15) : (0.1, 0.85)
    let start = card.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0)).withOffset(CGVector(dx: 0, dy: height))
    let end = card.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0)).withOffset(CGVector(dx: 0, dy: height))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
  }

  func testReducedMotionUsesTheFadeAndBothTapTargets() {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokTestReduceMotion", "YES"] + InboxLaunch.reset
    app.launch()
    app.expandTodayIfNeeded()
    let dot = element(app, "today-card-dot-today")
    if dot.waitForExistence(timeout: 10), !dot.isSelected {
      dot.tap()
    }
    let front = element(app, "today-agent-time")
    XCTAssertTrue(front.waitForExistence(timeout: 15))
    front.tap()
    let back = element(app, "today-details-title-fade")
    XCTAssertTrue(back.waitForExistence(timeout: 5))
    back.tap()
    XCTAssertTrue(front.waitForExistence(timeout: 5))
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  private func waitFor(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 20) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  private func attach(_ screenshot: XCUIScreenshot, _ name: String) {
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
