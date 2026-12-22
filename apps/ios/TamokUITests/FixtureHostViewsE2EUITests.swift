import XCTest

/// E2E for the navigation modes (TAM-22, PLAN phase 2 "Done when") against a real `tamok-host serve --fixtures`:
/// the host's repo catalog drives the folder view (repo → worktree, the idle `marketing-site` repo and the `Notes`
/// folder, `shop`'s logo served over the WebSocket); the recent view buckets by last activity. Read-only: nothing
/// is typed into an agent. Skipped without `scripts/e2e`.
@MainActor
final class FixtureHostViewsE2EUITests: TimedUITestCase {
  private var host = FixtureHost.unset

  override func setUp() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else {
      throw XCTSkip("Run through scripts/e2e: TAMOK_E2E_HOST and TAMOK_E2E_CODE are not set")
    }
    self.host = host
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
  }

  func testFolderGroupSurvivesRelaunchAndCountsWaitingSessionsWhenCollapsed() async throws {
    let app = launchPaired()
    app.otherElements["inbox-mode-picker"].buttons["Folders"].tap()
    func manage(_ app: XCUIApplication) {
      element(app, "inbox-sort-menu").tap()
      element(app, "folder-groups-manage").tapWhenReady()
    }
    manage(app)
    element(app, "folder-group-new").tap()
    let field = app.textFields["folder-group-name"]
    field.tap()
    field.typeText("Programming projects")
    app.buttons["Save"].tap()
    app.buttons["Done"].tapWhenReady()
    let folder = element(app, "group-repo:/Users/demo/dev/shop")
    scrollTo(folder, in: app)
    folder.press(forDuration: 0.9)
    app.buttons["Move to group…"].tapWhenReady()
    app.buttons["Programming projects"].tapWhenReady()
    app.terminate()
    let again = launchPaired(resetViews: false)
    let heading = element(again, "hosted-group-Programming projects")
    XCTAssertTrue(heading.waitForExistence(timeout: 10))
    scrollTo(heading, in: again)
    XCTAssertTrue(heading.label.contains("1 waiting"), heading.label)
    let shop = element(again, "group-repo:/Users/demo/dev/shop")
    XCTAssertTrue(shop.waitForExistence(timeout: 10))
    heading.tap()
    XCTAssertEqual(heading.value as? String, "Collapsed")
    XCTAssertFalse(shop.exists)
    shot(again, "e2e-folder-groups-collapsed")
    heading.tap()
    XCTAssertTrue(shop.waitForExistence(timeout: 10))
    shot(again, "e2e-folder-groups-expanded")
    manage(again)
    again.buttons["Edit Programming projects"].tap()
    again.buttons["Delete"].tapWhenReady()
    again.buttons["Delete Programming projects"].tapWhenReady()
    again.buttons["Done"].tapWhenReady()
    XCTAssertFalse(heading.exists)
    let state = try await host.state()
    let edits = state.audit.filter { $0.kind == "updateGroups" && $0.result == "ok" }
    XCTAssertEqual(edits.compactMap(\.detail), ["create", "move", "delete"])
    XCTAssertTrue(state.writes.isEmpty)
  }

  func testSwitchingBetweenAllThreeNavigationModes() async throws {
    let app = launchPaired()
    let picker = app.otherElements["inbox-mode-picker"]
    XCTAssertTrue(element(app, "group-status-Needs you").waitForExistence(timeout: 15))
    shot(app, "e2e-20-by-status")

    picker.buttons["Folders"].tap()
    XCTAssertTrue(element(app, "group-repo:/Users/demo/dev/shop").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "repo-logo-shop").waitForExistence(timeout: 10), "shop's logo from the host")
    XCTAssertTrue(element(app, "repo-monogram-api").exists)
    XCTAssertTrue(element(app, "session-fixture:auth").exists)
    let idle = element(app, "idle-/Users/demo/dev/marketing-site")
    scrollTo(idle, in: app)
    XCTAssertTrue(idle.exists, "the idle repo is a quick entry point")
    XCTAssertTrue(element(app, "idle-start-/Users/demo/dev/marketing-site").isEnabled, "the start sheet is available")
    XCTAssertFalse(element(app, "idle-/Users/demo/Documents/Notes").exists, "other folders start collapsed")
    shot(app, "e2e-21-by-folder")

    picker.buttons["Recent"].tap()
    XCTAssertTrue(element(app, "group-recent-0").waitForExistence(timeout: 10))
    shot(app, "e2e-22-recent")

    // The choice is remembered on the device.
    app.terminate()
    let again = launchPaired(resetViews: false)
    XCTAssertTrue(element(again, "group-recent-0").waitForExistence(timeout: 20))
    XCTAssertTrue(again.otherElements["inbox-mode-picker"].buttons["Recent"].isSelected)
    let state = try await host.state()
    XCTAssertTrue(state.writes.isEmpty, "nothing was typed into an agent: \(state.writes)")
  }

  func testAgentIsNamedInEveryLayoutAndOpeningItsLiveCardSendsNothing() async throws {
    let app = launchPaired()
    let picker = app.otherElements["inbox-mode-picker"]
    let session = element(app, "session-fixture:auth")
    let identity = "Claude · claude-opus-5-5"
    XCTAssertTrue(picker.waitForExistence(timeout: 15))
    XCTAssertFalse(picker.buttons["Hosts"].exists, "one machine needs no grouping by machine")
    for mode in ["Status", "Folders", "Recent", "Agents"] {
      XCTAssertTrue(InboxUITestNavigation.reveal(picker.buttons[mode], in: app, startingWith: .towardHeader), mode)
      picker.buttons[mode].tap()
      InboxUITestNavigation.revealSession(app, "fixture:auth")
      XCTAssertTrue(session.label.contains(identity), mode)
      XCTAssertEqual(session.label.ranges(of: "claude-opus-5-5").count, 1, mode)
    }
    XCTAssertTrue(element(app, "group-agent-Claude").exists)
    scrollTo(session, in: app)
    session.tap()
    let menu = element(app, "session-view-menu")
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    XCTAssertTrue(menu.label.contains("Claude"))
    XCTAssertFalse(menu.label.contains("claude-opus-5-5"))
    let chip = element(app, "session-model-chip")
    XCTAssertEqual(chip.value as? String, "Opus 5.5 · high")
    let pin = element(app, "session-pin-button")
    XCTAssertGreaterThan(menu.frame.width, app.frame.width / 2)
    XCTAssertLessThanOrEqual(menu.frame.maxX, pin.frame.minX)
    XCTAssertGreaterThanOrEqual(pin.frame.height, 44)
    // Idle, the composer is one row: the model, then the field.
    XCTAssertLessThanOrEqual(chip.frame.maxX, element(app, "composer-field").frame.minX + 1)
    for control in [menu, chip] {
      XCTAssertTrue(control.isHittable)
      XCTAssertGreaterThanOrEqual(control.frame.width, 44)
      XCTAssertGreaterThanOrEqual(control.frame.height, 44)
    }
    let back = app.navigationBars.buttons.element(boundBy: 0)
    XCTAssertLessThanOrEqual(back.frame.maxX, element(app, "session-status").frame.minX)
    shot(app, "session-title-and-composer-model")
    let live = element(app, "live-card-toggle")
    XCTAssertTrue(live.waitForExistence(timeout: 10))
    XCTAssertTrue(live.label.contains(identity))
    live.tap()
    let state = try await host.state()
    XCTAssertTrue(state.writes.isEmpty)
  }

  func testFixtureHostsTodayStatsReachBothTimeFigures() {
    let app = launchPaired()
    app.expandTodayIfNeeded()
    let dot = element(app, "today-card-dot-today")
    if dot.waitForExistence(timeout: 5), !dot.isSelected {
      dot.tap()
    }
    for id in ["today-agent-time", "today-active"] {
      let figure = element(app, id)
      let ready = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "exists == true AND value != nil AND value != 'unknown'"), object: figure
      )
      XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, id)
    }
  }

  func testLimitsShowsClaudeFromTheFixtureDaemon() {
    let app = launchPaired()
    let limits = element(app, "usage-strip")
    XCTAssertTrue(limits.waitForExistence(timeout: 15))
    limits.tap()
    let window = element(app, "limit-claude:session")
    XCTAssertTrue(window.waitForExistence(timeout: 10))
    XCTAssertTrue(window.label.contains("42 %"))
  }

  func testCIBadgeUpdatesWhenFixtureHostFailsTheChecks() async throws {
    let app = launchPaired()
    let badge = element(app, "pr-fixture:auth")
    XCTAssertTrue(badge.waitForExistence(timeout: 15))
    XCTAssertTrue(badge.label.contains("checks running"))
    try await host.post("/fixtures/sessions/state", json: [
      "sessionId": "fixture:auth", "state": "working", "ci": "failing",
    ])
    let changed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label CONTAINS %@", "checks failing, 1 check"), object: badge
    )
    await fulfillment(of: [changed], timeout: 15)
    badge.tap()
    XCTAssertTrue(element(app, "pr-sheet").waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "ci-check-swift").waitForExistence(timeout: 10))
    shot(app, "e2e-ci-failed-sheet")
    try await host.post("/fixtures/sessions/state", json: [
      "sessionId": "fixture:auth", "state": "working", "ci": "passing",
    ])
    XCTAssertTrue(app.staticTexts["Passing"].firstMatch.waitForExistence(timeout: 15))
    let state = try await host.state()
    XCTAssertTrue(state.writes.isEmpty)
  }

  // MARK: - Helpers

  private func launchPaired(resetViews: Bool = true) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "NO"] + (resetViews ? InboxLaunch.reset : InboxLaunch.disablePush) + [
      "-TamokPushExplanationDismissed", "YES",
      "-TamokE2EHost", host.baseURL.absoluteString, "-TamokE2EPairingCode", host.code,
    ]
    app.launch()
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: 20), "the app did not pair with the fixture host")
    return app
  }

  private func scrollTo(_ target: XCUIElement, in app: XCUIApplication) {
    ElementReadiness.attempt(6, until: target.isHittable) {
      element(app, "inbox").swipeUp()
    }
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
