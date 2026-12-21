import XCTest

/// Several machines in one app (TAM-55) on the demo's two simulated machines, "Robin's MacBook Pro" and "Mac mini":
/// one inbox with a machine badge on every row, the compact connection pills and their sheet, the machine view, a
/// folder merged across both machines, the Today card's per-machine breakdown and the machines in Settings.
@MainActor
final class MultiHostUITests: TimedUITestCase {
  func testOneInboxForTwoMachines() {
    let app = launch()
    checkInboxAndPills(app)
    checkTodayBreakdown(app)

    // By machine → multiplexer session.
    let picker = app.otherElements["inbox-mode-picker"]
    picker.buttons["Hosts"].tapWhenReady()
    // The expanded Today card and the usage strip can keep groups out of the lazy list until it scrolls.
    scrollIntoTheList(element(app, "group-machine:demo-mbp"), in: app, "the laptop")
    scrollIntoTheList(element(app, "worktree-machine:demo-mbp:zmx"), in: app, "the laptop's zmx sessions")
    scrollIntoTheList(element(app, "group-machine:demo-mini"), in: app, "the Mac mini")

    // The same checkout path and name on both machines is one folder.
    XCTAssertTrue(InboxUITestNavigation.reveal(picker, in: app, startingWith: .towardHeader))
    picker.buttons["Folders"].tapWhenReady()
    scrollIntoTheList(element(app, "group-repo:/Users/demo/dev/webshop"), in: app, "the shared folder")
    scrollIntoTheList(element(app, "session-mini-e2e"), in: app, "the Mac mini's session in it")
    scrollIntoTheList(element(app, "group-repo:/Users/demo/dev/homelab"), in: app, "the Mac mini's own repo")

    // Settings lists both machines, each with its own screen.
    XCTAssertTrue(InboxUITestNavigation.reveal(picker, in: app, startingWith: .towardHeader))
    picker.buttons["Status"].tapWhenReady()
    element(app, "settings-button").tapWhenReady()
    XCTAssertTrue(element(app, "settings-host-demo-mbp").waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(element(app, "settings-host-demo-mini").waitForExistence(timeout: ElementReadiness.timeout))
    element(app, "settings-host-demo-mini").tapWhenReady()
    XCTAssertTrue(
      app.switches["setting-pushDone"].waitForExistence(timeout: ElementReadiness.timeout),
      "the Mac mini's own settings"
    )
  }

  func testActingOnOneMachineLeavesTheOtherAlone() {
    let app = launch()
    InboxUITestNavigation.revealSession(app, "mini-backup")
    let laptopParser = element(app, "session-demo-parser")
    XCTAssertTrue(laptopParser.label.contains("Working"), laptopParser.label)
    InboxUITestNavigation.openSession(app, "mini-backup")
    XCTAssertTrue(
      app.staticTexts["Check that last night's backups ran and are restorable."]
        .waitForExistence(timeout: 10),
      "the Mac mini's transcript"
    )
    let stop = element(app, "composer-stop")
    XCTAssertTrue(stop.waitForExistence(timeout: 10), "the Mac mini's agent is working")
    stop.tap()
    XCTAssertTrue(app.staticTexts["Interrupted by user"].waitForExistence(timeout: 10), "the Mac mini's agent stopped")
    shot(app, "multihost-stopped-mini")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(waitFor(laptopParser, "label CONTAINS 'Working'"), "the laptop's agent kept working")
  }

  // MARK: - Helpers

  private func checkInboxAndPills(_ app: XCUIApplication) {
    let laptopRow = element(app, "session-demo-auth")
    let miniRow = element(app, "session-mini-backup")
    XCTAssertTrue(laptopRow.waitForExistence(timeout: ElementReadiness.timeout))
    // Each row gets its machine badge, and each pill its state, as that machine's snapshot arrives.
    XCTAssertTrue(waitFor(laptopRow, "label CONTAINS \"Robin's MacBook Pro\""), laptopRow.label)
    scrollIntoTheList(miniRow, in: app, "the Mac mini's sessions are in the same inbox")
    XCTAssertTrue(waitFor(miniRow, "label CONTAINS 'Mac mini'"), miniRow.label)

    // The pills open a sheet with each machine's latency and power.
    let pills = element(app, "connection-pills")
    XCTAssertTrue(InboxUITestNavigation.reveal(pills, in: app, startingWith: .towardHeader))
    let miniPill = app.buttons["connection-pill-demo-mini"]
    XCTAssertTrue(waitFor(miniPill, "label CONTAINS ', Live'"), miniPill.label)
    pills.tapWhenReady()
    XCTAssertTrue(element(app, "connection-banner-demo-mbp").waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(element(app, "connection-banner-demo-mini").waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(waitFor(element(app, "connection-banner-demo-mbp"), "label CONTAINS '82 %'"), "laptop battery")
    let sheetDone = element(app, "connection-sheet-done")
    sheetDone.tapWhenReady()
    XCTAssertTrue(sheetDone.waitForNonExistence(timeout: ElementReadiness.timeout))
  }

  private func checkTodayBreakdown(_ app: XCUIApplication) {
    app.expandTodayIfNeeded()
    let todayDot = app.buttons["today-card-dot-today"]
    XCTAssertTrue(todayDot.waitForExistence(timeout: ElementReadiness.timeout))
    todayDot.tapWhenReady()
    XCTAssertTrue(waitFor(todayDot, "isSelected == true"))
    // The card turns to the Today page with an animation; tap its figure once it has come to rest.
    let today = app.staticTexts["today-agent-time"]
    XCTAssertTrue(today.waitUntilHittable(), "today-agent-time is not on screen")
    let picker = app.otherElements["inbox-mode-picker"]
    XCTAssertTrue(picker.waitUntilSettled(), "inbox-mode-picker is not on screen")
    let pickerTop = picker.frame.minY
    today.tap()
    XCTAssertTrue(element(app, "today-machine-demo-mbp").waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(element(app, "today-machine-demo-mini").waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(element(app, "today-machine-total").waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertEqual(picker.frame.minY, pickerTop, accuracy: 1, "the breakdown keeps the grouping picker in place")
    let done = element(app, "today-details-done")
    done.tapWhenReady()
    XCTAssertTrue(done.waitForNonExistence(timeout: ElementReadiness.timeout))
    XCTAssertEqual(picker.frame.minY, pickerTop, accuracy: 1, "closing details keeps the picker ready to tap")
  }

  private func scrollIntoTheList(_ target: XCUIElement, in app: XCUIApplication, _ message: String) {
    XCTAssertTrue(
      InboxUITestNavigation.reveal(target, in: app, startingWith: .towardLater, requiresHitTesting: false), message
    )
  }

  private func launch() -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokPushExplanationDismissed", "YES"] + InboxLaunch.reset
    app.launch()
    return app
  }

  private func waitFor(
    _ element: XCUIElement,
    _ format: String,
    timeout: TimeInterval = ElementReadiness.timeout
  ) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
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
