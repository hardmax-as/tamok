import XCTest

/// Live typing (TAM-133) against the fixture host. "Deploy preview environment" (`fixture-herdr:deploy`) is the
/// scripted session that takes live typing; its fake agent keeps an input line, as a terminal would.
extension FixtureHostE2EUITests {
  static let liveSession = "fixture-herdr:deploy"

  func testLiveTypingMirrorsTheDraftAndOnlySendSubmits() async throws {
    let app = launchPaired()
    open(app, Self.liveSession)
    let indicator = element(app, "composer-live")
    XCTAssertTrue(indicator.waitForExistence(timeout: 10), "a live session shows the indicator before typing")
    XCTAssertTrue(indicator.label.hasPrefix("Live typing on"), indicator.label)
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("Release the lock")
    tapKeyboardTipAway(app)
    let typed = try await waitForInputLine(Self.liveSession, "Release the lock")
    XCTAssertEqual(typed, "Release the lock", "each edit reaches the terminal's input line")
    var writes = try await host.state().writes.filter { $0.sessionId == Self.liveSession }
    XCTAssertTrue(writes.allSatisfy { $0.kind == "liveDraft" && $0.key == nil }, "no Enter while typing")

    // Return adds a line break to the draft. It is never typed and never sends.
    field.typeText("\nthen retry")
    XCTAssertTrue(waitForLabelPrefix(indicator, "Live typing on. The first part"))
    writes = try await host.state().writes.filter { $0.sessionId == Self.liveSession }
    XCTAssertFalse(Self.terminalBytes(writes).contains { $0 == "\r" || $0 == "\n" })
    attachScreenshot(app, "e2e-live-typing")

    element(app, "composer-send").tap()
    XCTAssertTrue(app.staticTexts["Understood. Working on it."].waitForExistence(timeout: 10))
    writes = try await host.state().writes.filter { $0.sessionId == Self.liveSession }
    let enters = Self.terminalBytes(writes).filter { $0 == "\r" }.count
    XCTAssertEqual(enters, 1, "only Send submits, once")
    XCTAssertEqual(writes.last?.kind, "text", "a draft with a line break is pasted whole on Send")
    XCTAssertEqual(writes.last?.text, "Release the lock\nthen retry")
    XCTAssertEqual(Self.inputLine(writes.dropLast()), "", "Send removed the typed part before pasting")
    let audit = try await host.state().audit.filter { $0.sessionId == Self.liveSession }
    XCTAssertTrue(audit.contains { $0.kind == "liveDraft" })
    XCTAssertEqual(audit.last?.kind, "sendText")
  }

  func testTurningLiveTypingOffKeepsTheDraftOnThePhoneUntilSend() async throws {
    let app = launchPaired()
    element(app, "settings-button").tap()
    let toggle = app.switches["settings-live-typing"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 8))
    XCTAssertEqual(toggle.value as? String, "1", "live typing is on by default")
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    XCTAssertEqual(toggle.value as? String, "0")
    attachScreenshot(app, "e2e-live-typing-setting")
    element(app, "settings-done").tap()

    open(app, Self.liveSession)
    XCTAssertTrue(element(app, "composer-field").waitForExistence(timeout: 10))
    XCTAssertFalse(element(app, "composer-live").exists, "no indicator when live typing is off")
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("Status?")
    tapKeyboardTipAway(app)
    let beforeSend = try await host.state().writes
    XCTAssertTrue(beforeSend.isEmpty, "the draft stays on the phone")
    element(app, "composer-send").tap()
    XCTAssertTrue(app.staticTexts["Understood. Working on it."].waitForExistence(timeout: 10))
    let writes = try await host.state().writes
    XCTAssertEqual(writes.map(\.kind), ["text"])
    XCTAssertEqual(writes.first?.ptyInput, ["\u{1B}[200~Status?\u{1B}[201~", "\r"])
  }

  // MARK: Helpers

  /// Every byte the fake agents' terminals received, in order.
  static func terminalBytes(_ writes: [FixtureHost.Write]) -> String {
    writes.compactMap(\.ptyInput).map { $0.joined() }.joined()
  }

  /// What the fake agent's input line holds after `writes` (live edits only).
  static func inputLine(_ writes: some Sequence<FixtureHost.Write>) -> String {
    var line = Array(String().unicodeScalars)
    for write in writes where write.kind == "liveDraft" {
      line.removeLast(min(write.deleteCount ?? 0, line.count))
      line.append(contentsOf: (write.text ?? "").unicodeScalars)
    }
    var text = String.UnicodeScalarView()
    text.append(contentsOf: line)
    return String(text)
  }

  private func waitForInputLine(_ session: String, _ expected: String, timeout: Duration = .seconds(10)) async throws
    -> String
  {
    let deadline = ContinuousClock.now + timeout
    var line = ""
    while ContinuousClock.now < deadline {
      line = try await Self.inputLine(host.state().writes.filter { $0.sessionId == session })
      if line == expected {
        return line
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    return line
  }

  private func waitForLabelPrefix(_ element: XCUIElement, _ prefix: String, timeout: TimeInterval = 10) -> Bool {
    let predicate = NSPredicate(format: "label BEGINSWITH %@", prefix)
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  private func tapKeyboardTipAway(_ app: XCUIApplication) {
    let tip = app.buttons["Continue"]
    if tip.exists {
      tip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
  }

  private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
