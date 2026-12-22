import XCTest

/// The onboarding (TAM-50) against a real `tamok-host serve --fixtures` (`scripts/e2e`): the app waits for the
/// host at the typed address, pairs with the fixture code, saves a notification setting in the host's
/// config.json and installs hooks in the fixture host's throwaway home (never the real one) after the dry run,
/// and the host audits both writes. Skipped without `TAMOK_E2E_HOST` (plain `scripts/test`).
@MainActor
final class FixtureHostOnboardingE2EUITests: TimedUITestCase {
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

  func testOnboardingPairsSavesASettingAndInstallsHooksOnTheFixtureHost() async throws {
    let auditBefore = try await host.state().audit.count
    let app = XCUIApplication()
    app.launchArguments = [
      "-TamokOnboarding", "YES", "-TamokDemo", "NO", "-groupByRepo", "NO", "-TamokPushExplanationDismissed", "YES",
    ] + InboxLaunch.disablePush
    app.launch()

    XCTAssertTrue(element(app, "onboarding-continue").waitForExistence(timeout: 15))
    element(app, "onboarding-continue").tap()

    // Waiting for the Mac, then found.
    let address = element(app, "install-host-field")
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    address.tap()
    address.typeText(host.baseURL.absoluteString)
    XCTAssertTrue(waitFor(element(app, "host-reachability"), "label CONTAINS 'Found tamok-host'", timeout: 15))
    shot(app, "e2e-onboarding-1-found")
    element(app, "onboarding-continue").tap()

    // Pair with the address carried over and the fixture code.
    let code = element(app, "pair-code-field")
    XCTAssertTrue(code.waitForExistence(timeout: 5))
    code.tap()
    code.typeText(host.code)
    element(app, "pair-button").tap()

    // A setting saved on the host.
    let done = app.switches["setting-pushDone"]
    XCTAssertTrue(done.waitForExistence(timeout: 20), "paired, and the host's settings loaded")
    let before = done.value as? String
    done.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    XCTAssertTrue(waitFor(done, "value != %@", before ?? ""), "the toggle saved on the host")
    shot(app, "e2e-onboarding-2-notifications")
    element(app, "onboarding-continue").tap()

    // Hooks: the dry run first, then the second tap. A fresh scripts/e2e data dir has none installed.
    XCTAssertTrue(element(app, "tool-fixture").waitForExistence(timeout: 10), "the fixture source is connected")
    let install = element(app, "tool-claude-hooks-install")
    var installed = false
    if install.waitForExistence(timeout: 5) {
      install.tap()
      XCTAssertTrue(element(app, "hook-plan-confirm").waitForExistence(timeout: 10))
      XCTAssertTrue(element(app, "hook-plan-file-claude").label.contains("~/.claude/settings.json"))
      shot(app, "e2e-onboarding-3-hook-plan")
      element(app, "hook-plan-confirm").tap()
      installed = true
    }
    XCTAssertTrue(element(app, "tool-claude-hooks-connected").waitForExistence(timeout: 10))
    shot(app, "e2e-onboarding-4-tools")
    element(app, "onboarding-continue").tap()
    finishLastOnboardingSteps(app)
    XCTAssertTrue(element(app, "session-fixture:auth").waitForExistence(timeout: 15), "the inbox shows the host")

    // Each write's intent ("requested") comes before its outcome.
    let added = try await Array(host.state().audit.dropFirst(auditBefore))
    XCTAssertEqual(added.filter { $0.kind == "updateSettings" }.map(\.result), ["requested", "ok"], "\(added)")
    if installed {
      XCTAssertEqual(added.filter { $0.kind == "installHooks" }.map(\.result), ["requested", "ok"], "\(added)")
    }
  }

  func testDemoOnboardingKeepsPairingAndWritesOnlyToItsDemoHost() async throws {
    let app = XCUIApplication()
    app.launchArguments = [
      "-TamokDemo", "NO", "-TamokPushExplanationDismissed", "YES",
      "-TamokE2EHost", host.baseURL.absoluteString, "-TamokE2EPairingCode", host.code,
    ] + InboxLaunch.reset
    app.launch()
    XCTAssertTrue(element(app, "session-fixture:auth").waitForExistence(timeout: 20))
    element(app, "settings-button").tap()
    let pairedMachine = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings-host-")).firstMatch
    XCTAssertTrue(pairedMachine.waitForExistence(timeout: 10))
    let pairedIdentifier = pairedMachine.identifier
    let pairedLabel = pairedMachine.label
    let today = app.segmentedControls["settings-today-page"].buttons["Today"]
    ElementReadiness.attempt(10, until: visible(app, today)) {
      settingsList(app).swipeUp()
    }
    today.tapWhenReady()
    let auditBefore = try await host.state().audit.count

    showDemoOnboarding(app)
    XCTAssertTrue(element(app, "onboarding-welcome").waitForExistence(timeout: 5))
    element(app, "onboarding-demo-close").tapWhenReady()
    XCTAssertTrue(element(app, "onboarding-welcome").waitForNonExistence(timeout: ElementReadiness.timeout))
    showDemoOnboarding(app)
    completeDemoOnboarding(app)
    revealTowardSettingsTop(today, in: app)
    XCTAssertTrue(today.isSelected, "the demo's Earnings choice does not change the paired app's Today page")
    revealTowardSettingsTop(pairedMachine, in: app)
    XCTAssertEqual(pairedMachine.identifier, pairedIdentifier)
    // The paired host reconnects once the demo ends; its row reads "<name>, <address> · Live" again after that.
    XCTAssertTrue(pairedMachine.waitUntil("label == %@", pairedLabel), "\(pairedMachine.label) != \(pairedLabel)")
    XCTAssertEqual(app.switches["settings-demo-toggle"].value as? String, "0")
    pairedMachine.tap()
    XCTAssertTrue(element(app, "settings-host-address").waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "settings-unpair").exists)
    shot(app, "e2e-polish-pairing-preserved")
    app.navigationBars["Fixture A"].buttons.firstMatch.tap()
    XCTAssertTrue(element(app, "settings-pair-another").waitForExistence(timeout: 5))
    element(app, "settings-done").tapWhenReady()
    XCTAssertTrue(element(app, "session-fixture:auth").waitForExistence(timeout: 5))
    let auditAfter = try await host.state().audit.count
    XCTAssertEqual(auditAfter, auditBefore, "demo settings and hooks never write to the paired host")
  }

  private func completeDemoOnboarding(_ app: XCUIApplication) {
    element(app, "onboarding-continue").tap()
    element(app, "onboarding-skip-to-pair").tapWhenReady()
    let code = element(app, "pair-code-field")
    XCTAssertTrue(code.waitForExistence(timeout: 5))
    code.tap()
    code.typeText("DEMO2345")
    element(app, "pair-button").tap()
    let toggle = app.switches["setting-pushDone"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 10))
    // The page is still coming in when the switch exists, and a tap then is lost.
    XCTAssertTrue(toggle.waitUntilHittable(), "the push switch is ready")
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    XCTAssertTrue(waitFor(toggle, "value == '1'"))
    element(app, "onboarding-continue").tap()
    XCTAssertTrue(element(app, "tool-codex-hooks-install").waitForExistence(timeout: 10))
    element(app, "tool-codex-hooks-install").tapWhenReady()
    XCTAssertTrue(element(app, "hook-plan-confirm").waitForExistence(timeout: 10))
    element(app, "hook-plan-confirm").tapWhenReady()
    XCTAssertTrue(element(app, "tool-codex-hooks-connected").waitForExistence(timeout: 10))
    element(app, "onboarding-continue").tapWhenReady()
    element(app, "today-page-earnings").tapWhenReady()
    finishLastOnboardingSteps(app)
  }

  private func finishLastOnboardingSteps(_ app: XCUIApplication) {
    let done = element(app, "onboarding-done")
    if done.waitForExistence(timeout: 2) {
      done.tapWhenReady()
      XCTAssertTrue(done.waitForNonExistence(timeout: ElementReadiness.timeout))
      return
    }
    element(app, "onboarding-continue").tap()
    let skip = element(app, "onboarding-njunis-skip")
    XCTAssertTrue(skip.waitForExistence(timeout: 5))
    skip.tapWhenReady()
    XCTAssertTrue(skip.waitForNonExistence(timeout: ElementReadiness.timeout))
  }

  private func showDemoOnboarding(_ app: XCUIApplication) {
    let show = element(app, "settings-show-onboarding")
    ElementReadiness.attempt(10, until: visible(app, show)) {
      settingsList(app).swipeUp()
    }
    XCTAssertTrue(visible(app, show))
    show.tapWhenReady()
  }

  /// The Settings form, once the onboarding cover over it has gone and the form has settled. A swipe sent while
  /// the cover was still dismissing failed with "No matches found" for the collection view.
  private func settingsList(_ app: XCUIApplication) -> XCUIElement {
    let list = app.collectionViews.firstMatch
    XCTAssertTrue(element(app, "settings-done").waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(list.waitUntilSettled(), "the Settings form did not settle")
    return list
  }

  /// Recheck the target after the previous scroll settles. Another full swipe down at the top can dismiss
  /// the Settings sheet instead of scrolling it; use a short, slow drag wholly inside the form.
  private func revealTowardSettingsTop(_ target: XCUIElement, in app: XCUIApplication) {
    for attempt in 0 ... 10 {
      let list = settingsList(app)
      if ElementReadiness.wait(timeout: 2, until: {
        visible(app, target) && target.waitUntilSettled(timeout: 1) && visible(app, target)
      }) {
        return
      }
      guard attempt < 10 else {
        XCTFail("the Settings row should be visible after scrolling")
        return
      }
      let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
      let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
    }
  }

  private func visible(_ app: XCUIApplication, _ target: XCUIElement) -> Bool {
    // Snapshots throw instead of failing the test when the form recycles a row between two reads.
    guard let frame = try? target.snapshot().frame else { return false }
    let window = app.windows.firstMatch.frame
    return !frame.isEmpty && frame.minY >= window.minY + 90 && frame.maxY <= window.maxY - 20
  }

  private func waitFor(
    _ element: XCUIElement, _ format: String, _ arguments: Any..., timeout: TimeInterval = 5
  ) -> Bool {
    let predicate = NSPredicate(format: format, argumentArray: arguments)
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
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
