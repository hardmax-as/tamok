import XCTest

extension FixtureHostE2EUITests {
  func testReadEarlierTerminalOutputAtFitAndReturnToLive() async throws {
    let app = launchPaired()
    open(app, "fixture:docs")
    if !app.buttons["Terminal"].isHittable {
      element(app, "session-view-menu").tap()
    }
    app.buttons["Terminal"].tap()
    let screen = element(app, "terminal-screen")
    XCTAssertTrue(screen.waitForExistence(timeout: ElementReadiness.timeout))
    let live = app.buttons["terminal-return-live"]
    let early = app.staticTexts["Fixture output row 1"]
    let history = element(app, "terminal-history")
    pullForHistory(app, screen: screen, history: history)
    ElementReadiness.attempt(6, until: early.waitUntilHittable(timeout: 3)) {
      history.swipeDown()
    }
    XCTAssertTrue(early.waitUntilHittable(), "the first retained row is not on screen")
    // waitUntilHittable returns once the row has stopped moving, so the bounce after the swipe is over.
    let position = early.frame.minY
    // Changes and Chat keep the reading; back on Terminal the row is where it was once it has settled.
    app.buttons["Changes"].tapWhenReady()
    let viewMenu = element(app, "session-view-menu")
    XCTAssertTrue(viewMenu.waitUntil("value == %@", "Changes"), String(describing: viewMenu.value))
    app.buttons["Chat"].tapWhenReady()
    XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: ElementReadiness.timeout))
    app.buttons["Terminal"].tapWhenReady()
    XCTAssertTrue(live.waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(early.waitUntilHittable(), "the first retained row is not on screen after Changes and Chat")
    XCTAssertEqual(early.frame.minY, position, accuracy: 1)
    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:docs", "state": "working"])
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Working", timeout: ElementReadiness.timeout))
    XCTAssertEqual(early.frame.minY, position, accuracy: 1)
    history.swipeUp(velocity: .slow)
    let compact = app.buttons["detail-mode-compact"]
    XCTAssertTrue(compact.waitUntilHittable())
    XCTAssertEqual(compact.label, "Terminal")
    compact.tap()
    XCTAssertTrue(app.buttons["Changes"].waitUntilHittable())
    live.tapWhenReady()
    XCTAssertTrue(screen.waitForExistence(timeout: ElementReadiness.timeout))
    let state = try await host.state()
    XCTAssertTrue(state.writes.isEmpty)
  }

  func testDragReadsAPreviouslyObservedFullscreenGrid() async throws {
    let app = launchPaired()
    open(app, "fixture:auth")
    if !app.buttons["Terminal"].isHittable {
      element(app, "session-view-menu").tap()
    }
    app.buttons["Terminal"].tap()
    let screen = element(app, "terminal-screen")
    func displays(_ text: String) -> Bool {
      let check = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: screen)
      return XCTWaiter().wait(for: [check], timeout: 10) == .completed
    }
    XCTAssertTrue(displays("working…"))
    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:auth", "state": "idle"])
    XCTAssertTrue(displays("ready"))
    screen.swipeDown()
    XCTAssertTrue(app.buttons["terminal-return-live"].waitForExistence(timeout: 10))
    XCTAssertTrue(displays("working…"))
    XCTAssertTrue(app.staticTexts["terminal-history-status"].label.contains("Observed screen"))
    XCTAssertTrue(app.buttons["terminal-chat-history"].isHittable)
    app.buttons["terminal-return-live"].tap()
    XCTAssertTrue(displays("ready"))
    let state = try await host.state()
    XCTAssertTrue(state.writes.isEmpty)
  }

  func testNoEarlierRowsOpensChatHistory() async throws {
    let app = launchPaired()
    open(app, "fixture:auth")
    if !app.buttons["Terminal"].isHittable {
      element(app, "session-view-menu").tap()
    }
    app.buttons["Terminal"].tap()
    let screen = element(app, "terminal-screen")
    XCTAssertTrue(screen.waitForExistence(timeout: 10))
    screen.swipeDown()
    let chat = app.buttons["terminal-chat-history"]
    XCTAssertTrue(chat.waitForExistence(timeout: 10))
    let status = app.staticTexts["terminal-history-status"]
    XCTAssertEqual(status.label, "This capture has no earlier rows.")
    for _ in 0 ..< 3 {
      screen.swipeDown()
    }
    XCTAssertEqual(status.label, "This capture has no earlier rows.")
    XCTAssertTrue(app.buttons["terminal-read-history"].isHittable)
    XCTAssertTrue(screen.exists)
    chat.tap()
    XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 5))
    let state = try await host.state()
    XCTAssertTrue(state.writes.isEmpty)
  }

  /// Pulls the live grid down once the pane can read history. A pull before the session's capabilities and
  /// connection arrive does nothing ("Terminal history unavailable"), so wait for "Pull down to read" first, and
  /// pull again if a synthesized swipe was too quick to request a read.
  func pullForHistory(_ app: XCUIApplication, screen: XCUIElement, history: XCUIElement) {
    let status = app.staticTexts["terminal-history-status"]
    XCTAssertTrue(status.waitUntil("label == 'Pull down to read'"), "history is not readable: \(status.label)")
    XCTAssertTrue(screen.waitUntilSettled())
    ElementReadiness.attempt(3, until: history.exists) {
      screen.swipeDown()
      _ = history.waitForExistence(timeout: 10)
    }
    XCTAssertTrue(history.waitForExistence(timeout: ElementReadiness.timeout))
  }
}
