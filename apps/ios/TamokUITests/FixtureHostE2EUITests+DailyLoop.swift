import XCTest

extension FixtureHostE2EUITests {
  func testInboxHidesEarningsWithoutTheIntegration() throws {
    let withoutEarnings = try XCTUnwrap(FixtureHost.secondFromEnvironment())
    let app = launchPaired(to: withoutEarnings, arguments: ["-todayCardPage", "earnings"])
    let banner = element(app, "connection-banner")
    XCTAssertTrue(banner.waitUntil("label BEGINSWITH %@ AND value == 'live'", "Fixture B,"))
    app.expandTodayIfNeeded()
    XCTAssertTrue(element(app, "today-agent-time").waitUntilHittable())
    XCTAssertFalse(app.buttons["today-card-dot-earnings"].exists)
    XCTAssertFalse(element(app, "earnings-card").exists)
  }

  func testLiveCardShowsFixtureScreenAndStopSendsEscapeBeforeText() async throws {
    let app = launchPaired(arguments: ["-liveTyping", "NO"])
    open(app, "fixture:auth")
    element(app, "live-card-toggle").tapWhenReady()
    let lines = element(app, "live-card-lines")
    XCTAssertTrue(ElementReadiness.wait(timeout: 10) {
      lines.exists && lines.label.contains("Updating the session cookie handling")
        && lines.label.contains("Edit src/middleware/auth.ts")
    })
    let before = try await host.state()
    XCTAssertTrue(before.writes.isEmpty)

    let text = "Keep the old middleware."
    let field = element(app, "composer-field")
    field.tap()
    field.typeText(text)
    dismissKeyboardTip(app)
    element(app, "composer-stop").tapWhenReady()
    XCTAssertTrue(app.staticTexts["Understood. Working on it."].waitForExistence(timeout: 15))

    let writes = try await host.state().writes
    XCTAssertEqual(writes.map(\.sessionId), ["fixture:auth", "fixture:auth"])
    XCTAssertEqual(writes.map(\.ptyInput), [["\u{1B}"], ["\u{1B}[200~\(text)\u{1B}[201~", "\r"]])
  }

  func restartHost() async throws {
    let before = try await host.state().instance
    try await host.post("/fixtures/restart")
    try await host.waitForRestart(from: before)
  }

  func assertEachSessionListedOnce(_ app: XCUIApplication) {
    for id in ["fixture:auth", "fixture:tests", "fixture:docs", "fixture-herdr:deploy", "fixture-herdr:pick"] {
      let rows = app.buttons.matching(identifier: "session-\(id)")
      XCTAssertTrue(InboxUITestNavigation.reveal(rows.firstMatch, in: app, startingWith: .towardLater))
      XCTAssertEqual(rows.count, 1, id)
    }
  }
}
