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

  func testModelAndEffortAreSeparateConfirmedAndAuditedTaps() async throws {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "NO"] + InboxLaunch.reset + [
      "-TamokPushExplanationDismissed", "YES", "-TamokE2EHost", host.baseURL.absoluteString,
      "-TamokE2EPairingCode", host.code,
    ]
    app.launch()
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: 20))
    let row = element(app, "session-fixture:docs")
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    for _ in 0 ..< 5 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    row.tap()
    let chip = element(app, "session-model-chip")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    XCTAssertEqual(chip.value as? String, "GPT-6 Astra · high")
    chip.tap()
    element(app, "model-option-gpt-6-sol").tap()
    let before = try await host.state()
    XCTAssertTrue(before.writes.isEmpty, "Opening and selecting must never write")
    element(app, "model-switch").tap()
    let result = element(app, "model-result")
    XCTAssertTrue(result.waitForExistence(timeout: 15))
    XCTAssertEqual(result.label, "Change confirmed by the agent.")
    var state = try await host.state()
    XCTAssertEqual(state.writes.count, 1)
    XCTAssertEqual(state.writes.first?.text, "/model gpt-6-sol")
    XCTAssertEqual(state.writes.first?.ptyInput, ["\u{1B}[200~/model gpt-6-sol\u{1B}[201~", "\r"])
    app.buttons["Done"].tap()
    XCTAssertTrue((chip.value as? String)?.hasPrefix("GPT-6 Sol") == true)
    chip.tap()
    app.segmentedControls["model-setting"].buttons["Effort"].tap()
    element(app, "model-option-low").tap()
    let switchButton = element(app, "model-switch")
    for _ in 0 ..< 3 where !switchButton.isHittable {
      app.swipeUp()
    }
    switchButton.tap()
    XCTAssertTrue(result.waitForExistence(timeout: 15))
    XCTAssertEqual(result.label, "Change confirmed by the agent.")
    state = try await host.state()
    XCTAssertEqual(state.writes.map(\.text), ["/model gpt-6-sol", "/model --reasoning=low"])
    XCTAssertEqual(setModelAudit(state, sessionId: "fixture:docs"), ["requested", "ok", "requested", "ok"])
    app.buttons["Done"].tap()
    XCTAssertEqual(chip.value as? String, "GPT-6 Sol · low")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "e2e-model-confirmed"
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testClaudeDisablesWhileWorkingAndSwitchesWhenIdle() async throws {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "NO"] + InboxLaunch.reset + [
      "-TamokPushExplanationDismissed", "YES", "-TamokE2EHost", host.baseURL.absoluteString,
      "-TamokE2EPairingCode", host.code,
    ]
    app.launch()
    let row = element(app, "session-fixture:auth")
    XCTAssertTrue(row.waitForExistence(timeout: 20))
    for _ in 0 ..< 5 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    row.tap()
    let chip = element(app, "session-model-chip")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    XCTAssertEqual(chip.value as? String, "Opus 5.5 · high")
    chip.tap()
    let switchButton = element(app, "model-switch")
    XCTAssertTrue(element(app, "model-option-sonnet").waitForExistence(timeout: 5))
    element(app, "model-option-sonnet").tap()
    XCTAssertTrue(app.staticTexts["Current: claude-opus-5-5"].exists)
    XCTAssertEqual(switchButton.label, "Switch")
    XCTAssertFalse(switchButton.isEnabled)
    let beforeIdle = try await host.state()
    XCTAssertTrue(beforeIdle.writes.isEmpty)

    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:auth", "state": "idle"])
    XCTAssertTrue(waitForEnabled(switchButton))
    switchButton.tap()
    let result = element(app, "model-result")
    XCTAssertTrue(result.waitForExistence(timeout: 15))
    XCTAssertEqual(result.label, "Change confirmed by the agent.")
    app.segmentedControls["model-setting"].buttons["Effort"].tap()
    element(app, "model-option-low").tap()
    for _ in 0 ..< 3 where !switchButton.isHittable {
      app.swipeUp()
    }
    switchButton.tap()
    XCTAssertTrue(result.waitForExistence(timeout: 15))
    XCTAssertEqual(result.label, "Change confirmed by the agent.")
    app.buttons["Done"].tap()
    XCTAssertEqual(chip.value as? String, "Sonnet · low")
    let state = try await host.state()
    XCTAssertEqual(state.writes.map(\.text), ["/model sonnet", "/effort low"])
    XCTAssertEqual(setModelAudit(state, sessionId: "fixture:auth"), ["requested", "ok", "requested", "ok"])
  }

  private func setModelAudit(_ state: FixtureHost.State, sessionId: String) -> [String] {
    state.audit.filter { $0.kind == "setModel" && $0.sessionId == sessionId }.map(\.result)
  }

  private func waitForEnabled(_ element: XCUIElement) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: 5) == .completed
  }

  private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }
}
