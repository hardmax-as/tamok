import XCTest

@MainActor
final class FixtureHostModelE2EUITests: TimedUITestCase {
  private var host = FixtureHost.unset

  override func setUp() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else { throw XCTSkip("Run through scripts/e2e") }
    self.host = host
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
  }

  /// One page, one tap: model and effort go out as two confirmed, audited writes, model first.
  func testModelAndEffortOnOnePageAreTwoConfirmedAndAuditedWrites() async throws {
    let app = launch()
    InboxUITestNavigation.openSession(app, "fixture:docs")
    let chip = element(app, "session-model-chip")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    XCTAssertEqual(chip.value as? String, "GPT-6 Astra · high")
    chip.tap()
    element(app, "model-option-gpt-6-sol").tapWhenReady()
    tapScrolled(app, element(app, "model-option-low"))
    let before = try await host.state()
    XCTAssertTrue(before.writes.isEmpty, "Opening and selecting must never write")
    reveal(app, element(app, "model-change-model"))
    reveal(app, element(app, "model-change-effort"))
    tapScrolled(app, element(app, "model-switch"))
    let result = element(app, "model-result")
    XCTAssertTrue(result.waitForExistence(timeout: 15))
    XCTAssertEqual(result.label, "Both changes confirmed by the agent.")
    let state = try await host.state()
    XCTAssertEqual(state.writes.map(\.text), ["/model gpt-6-sol", "/model --reasoning=low"])
    XCTAssertEqual(state.writes.first?.ptyInput, ["\u{1B}[200~/model gpt-6-sol\u{1B}[201~", "\r"])
    XCTAssertEqual(setModelAudit(state, sessionId: "fixture:docs"), ["requested", "ok", "requested", "ok"])
    app.buttons["Done"].tap()
    XCTAssertEqual(chip.value as? String, "GPT-6 Sol · low")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "e2e-model-confirmed"
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// A working Claude Code session: nothing is typed until the turn ends, then the host switches by itself, even with
  /// the sheet closed. The chip shows the waiting switch meanwhile.
  func testClaudeSwitchesWhenTheTurnEnds() async throws {
    let app = launch()
    InboxUITestNavigation.openSession(app, "fixture:auth")
    let chip = element(app, "session-model-chip")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    XCTAssertEqual(chip.value as? String, "Opus 5.5 · high")
    chip.tap()
    XCTAssertTrue(element(app, "model-option-sonnet").waitForExistence(timeout: 5))
    XCTAssertEqual(element(app, "model-current").label, "Current: claude-opus-5-5")
    element(app, "model-option-sonnet").tapWhenReady()
    tapScrolled(app, element(app, "model-option-low"))
    XCTAssertFalse(element(app, "model-switch").exists, "A working agent gets no immediate switch")
    let afterTurn = element(app, "model-switch-after-turn")
    tapScrolled(app, afterTurn)
    // The kept switch shows at the top of the sheet, with Cancel.
    let kept = element(app, "model-scheduled")
    ElementReadiness.attempt(6, until: kept.exists && kept.isHittable) {
      app.swipeDown(velocity: .slow)
    }
    XCTAssertEqual(kept.label, "sonnet · low after this turn")
    XCTAssertTrue(element(app, "model-scheduled-cancel").exists)
    let waitingState = try await host.state()
    XCTAssertTrue(waitingState.writes.isEmpty, "Nothing is typed while the agent works")
    app.buttons["Done"].tap()
    XCTAssertTrue(waitForValue(chip) { $0.hasSuffix("sonnet · low after this turn") })
    let waiting = XCTAttachment(screenshot: app.screenshot())
    waiting.name = "e2e-model-after-turn"
    waiting.lifetime = .keepAlways
    add(waiting)

    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:auth", "state": "idle"])
    XCTAssertTrue(waitForValue(chip, timeout: 15) { $0 == "Sonnet · low" })
    let state = try await host.state()
    XCTAssertEqual(state.writes.map(\.text), ["/model sonnet", "/effort low"])
    XCTAssertEqual(setModelAudit(state, sessionId: "fixture:auth"), ["requested", "ok", "requested", "ok"])
  }

  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "NO"] + InboxLaunch.reset + [
      "-TamokPushExplanationDismissed", "YES", "-TamokE2EHost", host.baseURL.absoluteString,
      "-TamokE2EPairingCode", host.code,
    ]
    app.launch()
    return app
  }

  private func tapScrolled(_ app: XCUIApplication, _ element: XCUIElement) {
    reveal(app, element)
    element.tap()
  }

  /// The sheet is a lazy list: rows below the fold exist only once scrolled to.
  private func reveal(_ app: XCUIApplication, _ element: XCUIElement) {
    _ = element.waitForExistence(timeout: 2)
    ElementReadiness.attempt(6, until: element.exists && element.isHittable) {
      app.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(element.isHittable, "\(element) not reachable")
  }

  private func waitForValue(_ element: XCUIElement, timeout: TimeInterval = 5, _ matches: (String) -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let value = element.value as? String, matches(value) {
        return true
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    return false
  }

  private func setModelAudit(_ state: FixtureHost.State, sessionId: String) -> [String] {
    state.audit.filter { $0.kind == "setModel" && $0.sessionId == sessionId }.map(\.result)
  }

  private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }
}
