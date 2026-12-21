import XCTest

/// TAM-57: the expanded header scrolls away into native chrome, with no rows crossing its controls.
@MainActor
final class InboxHeaderUITests: TimedUITestCase {
  func testLocalInventoryOpensFromMachineDetails() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    element(app, "connection-pills").tapWhenReady()
    element(app, "local-models-demo-mbp").tapWhenReady()
    XCTAssertTrue(app.staticTexts["qwen3-coder:30b"].waitForExistence(timeout: 10), "the demo Mac's local models")
  }

  func testCompactHeaderShowsTheWorstMachineStateAndOpensDetails() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokDemoDropAfter", "5"] + InboxLaunch.reset
    app.launch()
    XCTAssertTrue(element(app, "connection-pills").waitForExistence(timeout: 15))
    scrollInbox(app, upward: true)
    let compact = element(app, "inbox-header-compact")
    XCTAssertTrue(compact.waitForExistence(timeout: 5))
    let dropped = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'dropped'"), object: compact)
    XCTAssertEqual(XCTWaiter().wait(for: [dropped], timeout: 30), .completed)
    XCTAssertTrue(compact.label.contains("2 machines"))
    shot(app, "header-one-machine-dropped")

    XCTAssertTrue(compact.isHittable)
    compact.tap()
    let laptop = element(app, "connection-banner-demo-mbp")
    XCTAssertTrue(laptop.waitForExistence(timeout: 5))
    XCTAssertEqual(laptop.value as? String, "dropped")
    XCTAssertEqual(element(app, "connection-banner-demo-mini").value as? String, "live")
    XCTAssertTrue(element(app, "connection-banner-demo-mbp-retry").isHittable)
    shot(app, "header-machine-details-after-drop")
    element(app, "connection-sheet-done").tap()
    XCTAssertTrue(compact.isHittable)
  }

  func testScrolledGroupMenuSwitchesModeAndReturnsToTop() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    let picker = app.otherElements["inbox-mode-picker"]
    XCTAssertTrue(picker.waitForExistence(timeout: 15))
    let menu = element(app, "inbox-group-menu")
    XCTAssertFalse(menu.isHittable)
    ElementReadiness.attempt(5, until: menu.isHittable) {
      scrollInbox(app, upward: true)
    }
    XCTAssertTrue(menu.isHittable)
    XCTAssertEqual(menu.value as? String, "Status")
    let bar = app.navigationBars.firstMatch.frame
    let top = element(app, "inbox-to-top")
    let details = element(app, "inbox-header-compact")
    for control in [top, menu, details] {
      XCTAssertTrue(control.isHittable)
      XCTAssertTrue(bar.contains(control.frame))
      XCTAssertGreaterThanOrEqual(control.frame.height + 0.0001, 44)
      XCTAssertGreaterThanOrEqual(control.frame.width + 0.0001, 44)
    }
    XCTAssertLessThanOrEqual(top.frame.maxX, menu.frame.minX)
    XCTAssertLessThanOrEqual(menu.frame.maxX, details.frame.minX)
    menu.tap()
    for name in ["Status", "Folders", "Recent", "Hosts", "Agents"] {
      XCTAssertTrue(app.buttons[name].firstMatch.waitUntilHittable(), name)
    }
    app.buttons["Agents"].firstMatch.tap()
    ElementReadiness.attempt(5, until: menu.isHittable) {
      scrollInbox(app, upward: true)
    }
    XCTAssertEqual(menu.value as? String, "Agents")
    shot(app, "compact-group-and-top")
    top.tap()
    let banner = element(app, "connection-pills")
    let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: banner)
    XCTAssertEqual(XCTWaiter().wait(for: [visible], timeout: 5), .completed)
    XCTAssertTrue(picker.buttons["Agents"].isSelected)
    XCTAssertFalse(menu.isHittable)
    XCTAssertTrue(element(app, "inbox-search-toggle").isHittable)
    XCTAssertTrue(element(app, "inbox-sort-menu").isHittable)
  }

  func testHeaderCollapsesAndRestores() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()

    let wordmark = element(app, "wordmark")
    let banner = element(app, "connection-pills")
    XCTAssertTrue(banner.waitForExistence(timeout: 15))
    XCTAssertTrue(wordmark.isHittable)
    XCTAssertTrue(banner.isHittable)
    XCTAssertLessThan(wordmark.frame.maxY, banner.frame.minY)
    XCTAssertLessThan(banner.frame.maxY, element(app, "today-disclosure").frame.minY)

    let expandedFrame = wordmark.frame.union(banner.frame)
    scrollInbox(app, upward: true)

    let compact = element(app, "inbox-header-compact")
    // Before the fix this measures the pinned wordmark/pill, exposing the original overlap.
    assertRowsClear(app, bar: compact.exists ? compact.frame : expandedFrame)
    XCTAssertTrue(compact.waitForExistence(timeout: 5))
    XCTAssertTrue(compact.label.contains("2 machines"))
    XCTAssertTrue(compact.isHittable)
    XCTAssertTrue(app.navigationBars.firstMatch.frame.contains(compact.frame))
    XCTAssertFalse(wordmark.isHittable)
    XCTAssertFalse(banner.isHittable)
    XCTAssertTrue(element(app, "settings-button").isHittable)

    compact.tap()
    XCTAssertTrue(element(app, "connection-banner-demo-mbp").waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "connection-banner-demo-mini").exists)
    let done = element(app, "connection-sheet-done")
    done.tap()
    XCTAssertTrue(done.waitForNonExistence(timeout: 5))

    ElementReadiness.attempt(4, until: wordmark.isHittable) {
      scrollInbox(app, upward: false)
    }
    XCTAssertTrue(wordmark.isHittable)
    XCTAssertTrue(banner.isHittable)
    XCTAssertFalse(compact.isHittable)
  }

  private func assertRowsClear(_ app: XCUIApplication, bar: CGRect) {
    let scrollFrame = app.scrollViews["inbox"].frame
    let top = max(scrollFrame.minY, app.navigationBars.firstMatch.frame.maxY)
    let visibleViewport = CGRect(
      x: scrollFrame.minX, y: top, width: scrollFrame.width, height: max(0, scrollFrame.maxY - top)
    )
    let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session-'"))
      .allElementsBoundByIndex
      .filter(\.isHittable)
    // Native chrome occludes the top of a scrolling row, but XCUITest returns its unclipped layout frame.
    // Measure the visible portion below that chrome. A header pinned in scroll content still fails this check.
    XCTAssertFalse(rows.isEmpty, "the test must inspect visible rows")
    for row in rows {
      let visibleFrame = row.frame.intersection(visibleViewport)
      XCTAssertFalse(visibleFrame.intersects(bar), "\(row.identifier) \(visibleFrame) overlaps header \(bar)")
    }
  }

  /// Start each drag in the session list, below the Today card's horizontal pager.
  private func scrollInbox(_ app: XCUIApplication, upward: Bool) {
    let inbox = app.scrollViews["inbox"]
    let start = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: upward ? 0.9 : 0.6))
    let end = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: upward ? 0.2 : 0.9))
    start.press(forDuration: 0.05, thenDragTo: end)
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
