import XCTest

/// E2E against a real `tamok-host serve --fixtures` process (TAM-10). `scripts/e2e` starts the host on a
/// free loopback port and passes `TAMOK_E2E_HOST` and `TAMOK_E2E_CODE` (the fixture-only reusable pairing
/// code) to the test runner. Without them (plain `scripts/test`) every test here is skipped.
///
/// Each test resets the fixture world, launches the app paired through the normal pairing path
/// (`-TamokE2EHost`, `-TamokE2EPairingCode`), and checks what the fake agents received through the host's
/// `/fixtures/state`. Every step attaches a screenshot.
@MainActor
final class FixtureHostE2EUITests: TimedUITestCase {
  private(set) var host = FixtureHost.unset

  override func setUp() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else {
      throw XCTSkip("Run through scripts/e2e: TAMOK_E2E_HOST and TAMOK_E2E_CODE are not set")
    }
    self.host = host
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
  }

  /// PLAN "Done when": ≥ 3 sessions from 2 sources, and a status change on screen within 1 s.
  func testInboxListsFixtureSessionsFromTwoSourcesAndShowsAStatusChangeWithinOneSecond() async throws {
    // Alphabetical agent groups keep the auth row in the same place when its state and activity time change.
    let app = launchPaired(arguments: ["-inboxMode", "agent", "-inboxSort", "nameAZ", "-TamokAppearance", "light"])
    for id in ["fixture:auth", "fixture:tests", "fixture:docs", "fixture-herdr:deploy", "fixture-herdr:pick"] {
      XCTAssertTrue(element(app, "session-\(id)").waitForExistence(timeout: 15), "missing \(id)")
    }
    XCTAssertTrue(waitForLive(element(app, "connection-banner")))
    let row = app.buttons["session-fixture:auth"].firstMatch
    let probe = FixtureStatusEdge(row: row, inbox: app.scrollViews["inbox"], screen: app.frame)
    XCTAssertTrue(row.label.contains("Working"))
    let original = try probe.capture()
    shot(original.screenshot, "e2e-01-inbox")
    XCTAssertEqual(original.color, .working, "the auth row's green edge must be on screen before the POST")

    let started = ContinuousClock.now
    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:auth", "state": "needsYouInput"])
    let posted = ContinuousClock.now
    var lowerBound = Duration.zero
    var frame = try probe.capture()
    while frame.color != .needsYou, started.duration(to: frame.finished) < .seconds(3) {
      if frame.color == .working {
        lowerBound = started.duration(to: frame.started)
      }
      frame = try probe.capture()
    }
    let upperBound = started.duration(to: frame.finished)
    shot(frame.screenshot, "e2e-02-status-changed")
    XCTAssertEqual(frame.color, .needsYou, "no orange edge by \(upperBound), POST took \(started.duration(to: posted))")

    let axStart = ContinuousClock.now
    let axLabel = row.label
    let axDuration = axStart.duration(to: .now)
    XCTAssertTrue(axLabel.contains("Needs you"), axLabel)
    XCTAssertTrue(probe.isOnEdge(of: row.frame), "the sampled edge must still belong to the auth row")
    let timing = "POST \(started.duration(to: posted)), visible edge in [\(lowerBound), \(upperBound)], "
      + "AX lookup \(axDuration)"
    XCTContext.runActivity(named: timing) { _ in }
    // Capture and sampling delay widen the interval. Only its conservative upper bound can certify the gate.
    XCTAssertLessThan(upperBound, .seconds(1), timing)
  }

  /// PLAN "Done when": open → transcript shows the scripted messages; the terminal shows the live screen.
  func testOpenShowsTheScriptedTranscriptAndTheLiveTerminal() async throws {
    let app = launchPaired()
    open(app, "fixture:auth")
    XCTAssertTrue(app.staticTexts["Updating the session cookie handling"].waitForExistence(timeout: 10))
    // The transcript holds an image preview too (TAM-25): the first message may be above the fold.
    let first = app.staticTexts["Move the auth check into a middleware and add tests."]
    for _ in 0 ..< 4 where !first.exists {
      element(app, "transcript").swipeDown()
    }
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Working"))
    shot(app, "e2e-03-transcript")
    if !app.buttons["Terminal"].isHittable {
      element(app, "session-view-menu").tap()
    }
    app.buttons["Terminal"].tap()
    let screen = element(app, "terminal-screen")
    let authGrid = "value CONTAINS %@ AND value CONTAINS %@"
    let authTitle = "Refactor auth middleware"
    XCTAssertTrue(screen.waitUntil(authGrid, authTitle, "╭─ working…"))
    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:auth", "state": "idle"])
    XCTAssertTrue(screen.waitUntil(authGrid, authTitle, "╭─ ready"))
    shot(app, "e2e-04-terminal")
  }

  func testOpeningKeysAndLatchingControlOnlyWritesOnTheLetterTap() async throws {
    let app = launchPaired()
    open(app, "fixture:docs")
    element(app, "composer-attach").tap()
    element(app, "composer-keys").tap()
    element(app, "key-ctrl").tap()
    let key = element(app, "key-ctrlR")
    XCTAssertTrue(key.waitForExistence(timeout: 5))
    let before = try await host.state()
    XCTAssertTrue(before.writes.isEmpty)
    key.tap()
    XCTAssertTrue(waitForLabel(element(app, "keys-status"), "Sent ⌃R"))
    let writes = try await host.state().writes
    XCTAssertEqual(writes.count, 1)
    XCTAssertEqual(writes.first?.ptyInput, ["\u{12}"])
  }

  func testExpandedPreviewOnlyWritesTheOriginalTextOnSend() async throws {
    let app = launchPaired()
    open(app, "fixture:docs")
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("First line")
    dismissKeyboardTip(app)
    let preview = element(app, "composer-preview")
    XCTAssertFalse(preview.exists)
    field.typeText("\nSecond line")
    preview.tap()
    XCTAssertEqual(element(app, "composer-preview-text").label, "First line⏎\nSecond line")
    element(app, "composer-preview-done").tap()
    let before = try await host.state()
    XCTAssertTrue(before.writes.isEmpty)
    element(app, "composer-send").tap()
    XCTAssertTrue(app.staticTexts["Understood. Working on it."].waitForExistence(timeout: 10))
    let writes = try await host.state().writes
    XCTAssertEqual(writes.count, 1)
    XCTAssertEqual(writes.first?.ptyInput, ["\u{1B}[200~First line\nSecond line\u{1B}[201~", "\r"])
  }

  /// PLAN "Done when": a fake permission prompt → approval card → Allow → the fake agent continues.
  func testAllowOnTheApprovalCardLetsTheFakeAgentContinue() async throws {
    let app = launchPaired()
    open(app, "fixture:tests")
    XCTAssertTrue(element(app, "approval-card").waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["npm test -- checkout.spec.ts"].exists, "the command shows before the buttons")
    shot(app, "e2e-06-approval")
    element(app, "approval-allow").tap()
    XCTAssertTrue(app.staticTexts["That worked. Continuing."].waitForExistence(timeout: 10))
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Idle"))
    XCTAssertFalse(element(app, "approval-card").exists)
    shot(app, "e2e-07-allowed")
    let answers = try await host.state().writes.filter { $0.kind == "answer" }
    XCTAssertEqual(answers.map(\.decision), ["allow"])
    XCTAssertEqual(answers.map(\.sessionId), ["fixture:tests"])
  }

  /// PLAN "Done when": … Deny → the fake agent stops.
  func testDenyOnTheApprovalCardStopsTheFakeAgent() async throws {
    let app = launchPaired()
    open(app, "fixture:tests")
    XCTAssertTrue(element(app, "approval-deny").waitForExistence(timeout: 10))
    element(app, "approval-deny").tap()
    let alert = app.alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["approval-deny-confirm"].firstMatch.tap()
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Idle"))
    XCTAssertFalse(element(app, "approval-card").exists)
    XCTAssertTrue(app.staticTexts["Permission denied"].waitForExistence(timeout: 10))
    shot(app, "e2e-08-denied")
    let answers = try await host.state().writes.filter { $0.kind == "answer" }
    XCTAssertEqual(answers.map(\.decision), ["deny"])
    // Stopped means stopped: no "That worked" turn follows.
    try await Task.sleep(for: .seconds(2))
    XCTAssertFalse(app.staticTexts["That worked. Continuing."].exists)
  }

  /// TAM-19: a numbered dialog that only the screen shows becomes the question card; nothing is typed until
  /// a choice is tapped, and then only that choice's digit.
  func testScreenParsedDialogShowsAsACardAndATapTypesOnlyTheDigit() async throws {
    let app = launchPaired()
    XCTAssertTrue(element(app, "session-fixture-herdr:pick").waitForExistence(timeout: 15))
    XCTAssertTrue(element(app, "uncertain-fixture-herdr:pick").exists, "a screen-parsed status is uncertain")
    open(app, "fixture-herdr:pick")
    XCTAssertTrue(element(app, "approval-card").waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["$ cargo test -p core"].exists, "the question shows above the choices")
    XCTAssertFalse(element(app, "approval-choice-0").isEnabled)
    XCTAssertFalse(element(app, "approval-choice-1").isEnabled)
    let choice = element(app, "approval-choice-2")
    XCTAssertTrue(choice.isEnabled)
    XCTAssertEqual(choice.label, "3. No, and tell Codex what to do differently (esc)")
    shot(app, "e2e-12-screen-dialog")
    try await Task.sleep(for: .seconds(1))
    let untouched = try await host.state().writes.filter { $0.sessionId == "fixture-herdr:pick" }
    XCTAssertTrue(untouched.isEmpty, "nothing may be typed before a tap: \(untouched)")

    choice.tap()
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Idle"))
    XCTAssertFalse(element(app, "approval-card").exists)
    shot(app, "e2e-13-screen-dialog-answered")
    let writes = try await host.state().writes.filter { $0.sessionId == "fixture-herdr:pick" }
    XCTAssertEqual(writes.count, 1, "\(writes)")
    XCTAssertEqual(writes.first?.ptyInput, ["3"])
  }

  /// PLAN "Done when": the app reconnects after the host restarts and after the app is backgrounded,
  /// without duplicate events.
  func testReconnectsAfterHostRestartAndBackgroundWithoutDuplicates() async throws {
    let app = launchPaired()
    let banner = element(app, "connection-banner")
    XCTAssertTrue(element(app, "session-fixture:docs").waitForExistence(timeout: 15))
    XCTAssertTrue(waitForLive(banner))

    open(app, "fixture:docs")
    let first = "Document every route in openapi.yaml."
    XCTAssertTrue(app.staticTexts[first].waitForExistence(timeout: 10))
    XCTAssertEqual(count(app, first), 1)

    // A real process restart: the host exits, scripts/e2e starts it again on the same port.
    try await restartHost()
    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:docs", "state": "working"])
    let status = element(app, "session-status")
    XCTAssertTrue(waitForLabel(status, "Working", timeout: 20))
    XCTAssertEqual(count(app, first), 1)
    shot(app, "e2e-09-after-restart")

    // Kill the existing socket while the app is at Home. Only the replacement host has this update.
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(ElementReadiness.wait {
      [.runningBackground, .runningBackgroundSuspended].contains(app.state)
    })
    try await restartHost()
    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:docs", "state": "needsYouInput"])
    app.activate()
    XCTAssertTrue(waitForLabel(status, "Needs you", timeout: 20))

    let text = "Still there?"
    let field = element(app, "composer-field")
    field.tap()
    field.typeText(text)
    dismissKeyboardTip(app)
    element(app, "composer-send").tap()
    XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "delivery-delivered").waitForExistence(timeout: 15))
    let writes = try await host.state().writes
    XCTAssertEqual(writes.map(\.sessionId), ["fixture:docs"])
    XCTAssertEqual(writes.map(\.text), [text])

    XCTAssertEqual(count(app, text), 1)
    XCTAssertEqual(count(app, first), 1)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    // Opening the lower session scrolled the inbox: its connection now lives in the compact native bar.
    XCTAssertTrue(waitForLive(element(app, "inbox-header-compact"), timeout: 20))
    assertEachSessionListedOnce(app)
    shot(app, "e2e-10-after-background")
  }

  /// PLAN "Done when": the earnings card shows today's figure ticking up with the fake njunis.
  func testEarningsCardTicksWithTheFakeNjunis() {
    let app = launchPaired()
    app.expandTodayIfNeeded()
    let dot = element(app, "today-card-dot-earnings")
    XCTAssertTrue(dot.waitForExistence(timeout: 15))
    dot.tap()
    XCTAssertTrue(element(app, "earnings-card").waitForExistence(timeout: 15))
    XCTAssertTrue(element(app, "session-fixture:auth").waitForExistence(timeout: 5))
    let today = element(app, "earnings-today")
    let first = today.value as? String
    XCTAssertNotNil(first)
    let ticked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", first ?? ""), object: today)
    XCTAssertEqual(XCTWaiter().wait(for: [ticked], timeout: 6), .completed, "today's figure must tick")
    today.tap()
    XCTAssertTrue(element(app, "earnings-active-repos").label.contains("tamok"))
    XCTAssertTrue(element(app, "earnings-hours").exists)
    shot(app, "e2e-11-earnings")
    element(app, "earnings-repositories").tap()
    XCTAssertTrue(app.navigationBars["Time per repo"].waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "earnings-active-tamok").label.contains("North Studio"))
    XCTAssertTrue(element(app, "earnings-repo-Today-tamok").exists)
  }
}

extension FixtureHostE2EUITests {
  /// PLAN "Done when": reply → the fake agent receives exactly the text plus Enter; the audit log has its
  /// intent and one outcome.
  func testReplyReachesTheFakeAgentAsTextPlusEnterWithOneAuditEntry() async throws {
    let text = "Please add an example request to each documented route. "
      + "Include the expected response and explain how callers should handle an empty result."
    // The audit log is append-only and outlives `/fixtures/reset`, so count what this test adds.
    try await host.post("/fixtures/delay-next-text")
    let auditBefore = try await host.state().audit.count
    let app = launchPaired()
    open(app, "fixture:docs")
    XCTAssertTrue(app.staticTexts["Document every route in openapi.yaml."].waitForExistence(timeout: 10))
    let field = element(app, "composer-field")
    field.tap()
    field.typeText(text)
    dismissKeyboardTip(app)
    app.staticTexts["Done. The OpenAPI file now documents every route."].tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    app.buttons["Terminal"].tap()
    XCTAssertTrue(element(app, "terminal-screen").waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, text)
    app.buttons["Chat"].tapWhenReady()
    XCTAssertTrue(app.buttons["Chat"].waitUntil("selected == YES"), "Chat is selected before checking the transcript")
    let reply = app.scrollViews["transcript"].staticTexts["Done. The OpenAPI file now documents every route."]
    XCTAssertTrue(reply.waitForExistence(timeout: ElementReadiness.timeout), "Chat loaded the docs session again")
    XCTAssertEqual(field.value as? String, text)
    let beforeSend = try await host.state()
    XCTAssertTrue(beforeSend.writes.isEmpty)
    XCTAssertTrue(element(app, "composer-send").waitForExistence(timeout: 5))
    element(app, "composer-send").tap()
    XCTAssertTrue(element(app, "delivery-sending").waitForExistence(timeout: 5))
    XCTAssertEqual(count(app, text), 1)
    let sentReplies = app.staticTexts.matching(NSPredicate(format: "label == %@", text))
    XCTAssertTrue(
      sentReplies.firstMatch.waitForExistence(timeout: 10),
      "The exact wrapped draft appears in the transcript."
    )
    XCTAssertEqual(sentReplies.count, 1)
    XCTAssertTrue(element(app, "delivery-delivered").waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Understood. Working on it."].waitForExistence(timeout: 10))
    XCTAssertEqual(count(app, text), 1)
    XCTAssertFalse(element(app, "delivery-sending").exists)
    XCTAssertTrue(element(app, "delivery-delivered").exists)
    shot(app, "e2e-05-reply")

    let state = try await host.state()
    let writes = state.writes.filter { $0.sessionId == "fixture:docs" }
    XCTAssertEqual(writes.count, 1, "\(writes)")
    XCTAssertEqual(writes.first?.kind, "text")
    XCTAssertEqual(writes.first?.ptyInput, ["\u{1B}[200~\(text)\u{1B}[201~", "\r"])
    // The write's intent ("requested") comes before its outcome.
    let added = Array(state.audit.dropFirst(auditBefore))
    XCTAssertEqual(added.map(\.result), ["requested", "ok"], "\(added)")
    XCTAssertEqual(added.map(\.kind), ["sendText", "sendText"])
    XCTAssertEqual(added.map(\.sessionId), ["fixture:docs", "fixture:docs"])
    XCTAssertEqual(added.map(\.byteCount), [text.utf8.count, text.utf8.count])
  }
}

extension FixtureHostE2EUITests {
  func launchPaired(to fixture: FixtureHost? = nil, arguments: [String] = []) -> XCUIApplication {
    let pairedHost = fixture ?? host
    let app = XCUIApplication()
    app.launchArguments = [
      "-TamokDemo", "NO",
    ] + InboxLaunch.reset + [
      "-TamokPushExplanationDismissed",
      "YES",
      "-TamokE2EHost",
      pairedHost.baseURL.absoluteString,
      "-TamokE2EPairingCode",
      pairedHost.code,
    ] + arguments
    app.launch()
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: 20), "the app did not pair with the fixture host")
    return app
  }

  func open(_ app: XCUIApplication, _ sessionId: String) {
    let row = element(app, "session-\(sessionId)")
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    for _ in 0 ..< 4 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    row.tap()
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 10))
  }

  private func count(_ app: XCUIApplication, _ label: String) -> Int {
    app.staticTexts.matching(NSPredicate(format: "label == %@", label)).count
  }

  func dismissKeyboardTip(_ app: XCUIApplication) {
    let tip = app.buttons["Continue"]
    if tip.exists {
      tip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    shot(app.screenshot(), name)
  }

  private func shot(_ screenshot: XCUIScreenshot, _ name: String) {
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 10) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  /// The connection pill reads "<host>, Live, …" while connected.
  private func waitForLive(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
    let predicate = NSPredicate(format: "label CONTAINS %@", ", Live")
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }
}
