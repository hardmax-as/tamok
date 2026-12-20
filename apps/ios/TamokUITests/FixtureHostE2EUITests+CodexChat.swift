import XCTest

extension FixtureHostE2EUITests {
  func testVerifiedCodexChatSendsFromTheInbox() async throws {
    // scripts/e2e codex-chat supplies the row discovered by the real zmx adapter.
    let target = ProcessInfo.processInfo.environment["TAMOK_E2E_CODEX_ROW"] ?? "fixture:docs"
    let app = launchPaired(arguments: ["-liveTyping", "NO", "-inboxMode", "agent"])
    open(app, target)
    XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["Read-only conversation"].exists)
    let field = element(app, "composer-field")
    XCTAssertTrue(field.isEnabled)
    let before = try await host.state().audit.count
    field.tap()
    field.typeText("Fixture reply")
    dismissKeyboardTip(app)
    let send = element(app, "composer-send")
    XCTAssertTrue(send.isEnabled)
    send.tap()
    let deadline = ContinuousClock.now + .seconds(10)
    var audit = try await Array(host.state().audit.dropFirst(before))
    while !audit.contains(where: { $0.result == "ok" }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(100))
      audit = try await Array(host.state().audit.dropFirst(before))
    }
    XCTAssertEqual(audit.map(\.kind), ["sendText", "sendText"])
    XCTAssertEqual(audit.map(\.sessionId), [target, target])
    XCTAssertEqual(audit.map(\.result), ["requested", "ok"])
  }
}
