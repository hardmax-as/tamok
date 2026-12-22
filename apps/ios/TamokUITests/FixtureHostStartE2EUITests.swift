import XCTest

/// The phone's explicit Start tap reaches the fixture host, creates a session and preserves the first prompt.
@MainActor
final class FixtureHostStartE2EUITests: TimedUITestCase {
  func testStartsFromAnIdleRepoWithANewWorktree() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else { throw XCTSkip("Run through scripts/e2e") }
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
    let auditBefore = try await host.state().audit.count
    let app = launch(host)
    let start = startButton(in: app)
    start.tap()
    let brief = element(app, "start-brief")
    XCTAssertTrue(element(app, "start-sheet").waitForExistence(timeout: 10))
    let beforeTap = try await host.state()
    XCTAssertFalse(beforeTap.audit.dropFirst(auditBefore).contains { $0.kind == "startSession" })
    enableNewWorktree(in: app)
    let branch = element(app, "start-branch")
    XCTAssertTrue(branch.waitForExistence(timeout: 5))
    branch.tap()
    branch.typeText("feat/phone-start")
    ElementReadiness.attempt(3, until: brief.isHittable) {
      app.swipeUp()
    }
    brief.tap()
    let prompt = "Review the landing page from my phone."
    brief.typeText(prompt)
    let confirm = element(app, "start-confirm")
    ElementReadiness.attempt(3, until: confirm.isHittable) {
      app.swipeUp()
    }
    XCTAssertTrue(confirm.isEnabled)
    confirmAndRead(prompt, in: app, button: confirm)
    let added = try await host.state().audit.dropFirst(auditBefore)
    XCTAssertEqual(added.filter { $0.kind == "startSession" && $0.result == "ok" }.count, 1)
    recordFirstPrompt(app)

    // The new session is in the inbox too.
    app.navigationBars.buttons.element(boundBy: 0).tap()
    let status = app.otherElements["inbox-mode-picker"].buttons["Status"]
    XCTAssertTrue(InboxUITestNavigation.reveal(status, in: app, startingWith: .towardHeader))
    status.tap()
    let started = NSPredicate(format: "identifier BEGINSWITH %@", "session-fixture:started-")
    let row = app.buttons.matching(started).firstMatch
    XCTAssertTrue(InboxUITestNavigation.reveal(row, in: app, startingWith: .towardLater), "the inbox lists the session")
  }

  func testConfiguredStartCanBeCancelledThenConfirmedOnce() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else { throw XCTSkip("Run through scripts/e2e") }
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
    let before = try await host.state()
    let app = launch(host)
    let start = startButton(in: app)
    start.tap()
    selectLaunchOptions(in: app)
    app.buttons["Cancel"].tap()
    let cancelled = try await host.state()
    XCTAssertEqual(cancelled.writes.count, before.writes.count)
    XCTAssertFalse(cancelled.audit.dropFirst(before.audit.count).contains { $0.kind == "startSession" })
    start.tap()
    selectLaunchOptions(in: app)
    let prompt = "Review the selected launch settings."
    let brief = element(app, "start-brief")
    ElementReadiness.attempt(3, until: brief.isHittable) {
      app.swipeUp()
    }
    brief.tap()
    brief.typeText(prompt)
    let confirm = element(app, "start-confirm")
    ElementReadiness.attempt(5, until: confirm.isHittable) {
      app.swipeUp()
    }
    XCTAssertTrue(element(app, "start-command").label.contains("claude --model opus --effort high"))
    confirmAndRead(prompt, in: app, button: confirm)
    let chip = element(app, "session-model-chip")
    XCTAssertEqual(chip.value as? String, "Opus · high")
    let audit = try await host.state().audit.dropFirst(before.audit.count)
    XCTAssertEqual(audit.filter { $0.kind == "startSession" && $0.result == "ok" }.count, 1)
  }

  func testActiveRepoOpensItsOwnFolderAndCancelsWithoutWrites() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else { throw XCTSkip("Run through scripts/e2e") }
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
    let app = launch(host)
    let repo = "/Users/demo/dev/engine"
    let start = startButton(in: app, id: "repo-start-" + repo)
    // The fixture's only engine worktree already hosts this session.
    XCTAssertTrue(element(app, "session-fixture-herdr:pick").waitForExistence(timeout: 10))
    let before = try await host.state()
    start.tap()
    XCTAssertTrue(app.staticTexts[repo].waitForExistence(timeout: 10))
    enableNewWorktree(in: app)
    let branch = element(app, "start-branch")
    branch.tap()
    branch.typeText("feat/active-repo")
    app.buttons["Cancel"].tap()
    XCTAssertTrue(start.waitForExistence(timeout: 5))
    let cancelled = try await host.state()
    XCTAssertEqual(cancelled.writes.count, before.writes.count)
    XCTAssertEqual(cancelled.audit.count, before.audit.count)

    start.tap()
    XCTAssertTrue(app.staticTexts[repo].waitForExistence(timeout: 10))
    XCTAssertEqual(app.switches["start-new-worktree"].value as? String, "0")
    XCTAssertFalse(branch.exists)
    app.buttons["Cancel"].tap()
  }

  func testOpenCodeCanBeCancelledThenStartedFromThePlacePicker() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else { throw XCTSkip("Run through scripts/e2e") }
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
    let before = try await host.state()
    let app = launch(host)
    let start = startButton(in: app)
    let prompt = "Review this folder with OpenCode."
    for cancel in [true, false] {
      start.tap()
      let folder = element(app, "start-folder")
      XCTAssertTrue(folder.waitForExistence(timeout: 10))
      folder.tapWhenReady()
      let location = element(app, "start-location-/Users/demo/.supacode/repos/marketing-site/pricing-page")
      ElementReadiness.attempt(8, until: location.isHittable) {
        app.swipeUp()
      }
      location.tap()
      XCTAssertTrue(element(app, "start-conversation").waitForExistence(timeout: 10))
      element(app, "start-agent").tapWhenReady()
      app.buttons["OpenCode"].firstMatch.tapWhenReady()
      // OpenCode takes a conversation like the others, but no model, effort or permission setting.
      XCTAssertTrue(element(app, "start-model").waitForNonExistence(timeout: 10))
      XCTAssertTrue(element(app, "start-conversation").exists)
      if cancel {
        app.buttons["Cancel"].tap()
        let cancelled = try await host.state()
        XCTAssertEqual(cancelled.writes.count, before.writes.count)
        XCTAssertEqual(cancelled.audit.count, before.audit.count)
      } else {
        let brief = element(app, "start-brief")
        ElementReadiness.attempt(3, until: brief.isHittable) {
          app.swipeUp()
        }
        brief.tap()
        brief.typeText(prompt)
        let confirm = element(app, "start-confirm")
        ElementReadiness.attempt(5, until: confirm.isHittable) {
          app.swipeUp()
        }
        XCTAssertEqual(element(app, "start-command").label, "opencode --prompt=" + prompt.debugDescription)
        confirmAndRead(prompt, in: app, button: confirm)
      }
    }
    let audit = try await host.state().audit.dropFirst(before.audit.count)
    XCTAssertEqual(audit.filter { $0.kind == "startSession" && $0.result == "ok" }.count, 1)
  }

  func startButton(
    in app: XCUIApplication, id: String = "idle-start-/Users/demo/dev/marketing-site"
  ) -> XCUIElement {
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: 30))
    app.otherElements["inbox-mode-picker"].buttons["Folders"].tap()
    let start = element(app, id)
    ElementReadiness.attempt(8, until: start.waitUntilHittable(timeout: 3)) {
      element(app, "inbox").swipeUp()
    }
    XCTAssertTrue(start.isEnabled)
    return start
  }

  func confirmAndRead(_ prompt: String, in app: XCUIApplication, button confirm: XCUIElement) {
    confirm.tap()
    XCTAssertTrue(element(app, "start-confirm").waitForNonExistence(timeout: 15))
    // A confirmed start opens the new session by itself.
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 15), "the started session opens")
    XCTAssertTrue(app.staticTexts[prompt].waitForExistence(timeout: 15))
  }

  private func selectLaunchOptions(in app: XCUIApplication) {
    for (id, choice) in [("start-model", "opus"), ("start-effort", "high")] {
      let picker = element(app, id)
      XCTAssertTrue(picker.waitForExistence(timeout: 10))
      XCTAssertTrue(picker.waitUntil("enabled == true", timeout: 10), "\(id) must be enabled")
      // Scroll only for a row that is off screen. On a loaded machine a visible row can take longer than a short wait
      // to be called hittable, and a swipe then moves it away.
      ElementReadiness.attempt(3, until: app.frame.contains(picker.frame)) {
        app.swipeUp()
      }
      picker.tapWhenReady()
      let option = app.buttons[choice].firstMatch
      option.tapWhenReady()
      // On a loaded simulator the native menu can drop the first tap while it is presenting.
      // Retry only a still-open choice; a dismissed menu with the wrong selection must fail.
      for _ in 0 ..< 2 {
        if picker.waitUntil("label CONTAINS %@", choice, timeout: 3) || !option.exists {
          break
        }
        option.tapWhenReady()
      }
      XCTAssertTrue(picker.waitUntil("label CONTAINS %@", choice, timeout: 10), "\(id) must select \(choice)")
    }
  }

  private func enableNewWorktree(in app: XCUIApplication) {
    let toggle = app.switches["start-new-worktree"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    // The accessibility element spans the row; its centre misses the actual switch in a Form.
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: toggle)
    XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 5), .completed, "New worktree must be enabled")
  }

  private func recordFirstPrompt(_ app: XCUIApplication) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "e2e-start-first-prompt"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func launch(_ host: FixtureHost) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "NO"] + InboxLaunch.reset + [
      "-TamokPushExplanationDismissed", "YES", "-TamokE2EHost", host.baseURL.absoluteString,
      "-TamokE2EPairingCode", host.code,
    ]
    app.launch()
    return app
  }

  func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }
}
