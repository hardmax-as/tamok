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

  /// A working Claude Code session: the sheet says to wait and sends nothing; once idle, one tap switches both.
  func testClaudeWaitsWhileWorkingAndSwitchesBothWhenIdle() async throws {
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
    let switchButton = element(app, "model-switch")
    reveal(app, switchButton)
    XCTAssertFalse(switchButton.isEnabled)
    XCTAssertTrue(element(app, "model-readonly-note").exists)
    let waiting = try await host.state()
    XCTAssertTrue(waiting.writes.isEmpty, "Nothing is typed while the agent works")

    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:auth", "state": "idle"])
    XCTAssertTrue(waitForEnabled(switchButton))
    switchButton.tap()
    let result = element(app, "model-result")
    XCTAssertTrue(result.waitForExistence(timeout: 15))
    XCTAssertEqual(result.label, "Both changes confirmed by the agent.")
    app.buttons["Done"].tap()
    XCTAssertEqual(chip.value as? String, "Sonnet · low")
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

  private func waitForEnabled(_ element: XCUIElement) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: 5) == .completed
  }

  private func setModelAudit(_ state: FixtureHost.State, sessionId: String) -> [String] {
    state.audit.filter { $0.kind == "setModel" && $0.sessionId == sessionId }.map(\.result)
  }

  private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }
}
