import XCTest

/// Several machines against two real `tamok-host serve --fixtures` processes (TAM-55). `scripts/e2e` starts
/// "Fixture A" and "Fixture B" on two loopback ports with the same fixture sessions, so every session id exists on
/// both: the app must keep them apart. Skipped without `TAMOK_E2E_HOST_B` (plain `scripts/test`).
///
/// The app pairs with A through the E2E launch path, then with B through Settings → "Pair another machine", sees
/// both machines' sessions with their badges, replies in B's session, and A's fake agent receives nothing.
@MainActor
final class FixtureMultiHostE2EUITests: TimedUITestCase {
  private var hostA = FixtureHost.unset
  private var hostB = FixtureHost.unset

  override func setUp() async throws {
    continueAfterFailure = false
    guard let first = FixtureHost.fromEnvironment(), let second = FixtureHost.secondFromEnvironment() else {
      throw XCTSkip("Run through scripts/e2e: TAMOK_E2E_HOST_B and TAMOK_E2E_CODE_B are not set")
    }
    hostA = first
    hostB = second
    for host in [first, second] {
      try await host.waitUntilUp()
      try await host.post("/fixtures/reset")
    }
  }

  func testPairBothSeeBothWithBadgesActOnOneAndTheOtherIsUntouched() async throws {
    let app = launchPairedWithA()
    pairB(app)

    // Both machines' sessions, kept apart, each with its machine's badge.
    let onA = row(app, "fixture:docs", on: "Fixture A")
    let onB = row(app, "fixture:docs", on: "Fixture B")
    XCTAssertTrue(element(app, "connection-pills").exists, "one compact pill per machine")
    let pills = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'connection-pill-'"))
    XCTAssertEqual(pills.count, 2)
    shot(app, "e2e-multihost-1-inbox")

    // Reply in B's session only.
    let text = "Only the second machine gets this"
    for id in ["fixture:tests", "fixture:auth", "fixture-herdr:deploy", "fixture:docs"] {
      for machine in ["Fixture A", "Fixture B"] {
        let target = row(app, id, on: machine)
        XCTAssertTrue(InboxUITestNavigation.reveal(target, in: app, startingWith: .towardLater), "\(id) on \(machine)")
      }
    }
    onB.tap()
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Document every route in openapi.yaml."].waitForExistence(timeout: 10))
    let field = element(app, "composer-field")
    field.tap()
    field.typeText(text)
    let tip = app.buttons["Continue"]
    if tip.exists {
      tip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
    XCTAssertTrue(element(app, "composer-send").waitForExistence(timeout: 5))
    element(app, "composer-send").tap()
    XCTAssertTrue(app.staticTexts["Understood. Working on it."].waitForExistence(timeout: 10))
    shot(app, "e2e-multihost-2-replied-on-b")

    let writesB = try await hostB.state().writes.filter { $0.sessionId == "fixture:docs" }
    XCTAssertEqual(writesB.count, 1, "\(writesB)")
    XCTAssertEqual(writesB.first?.ptyInput, ["\u{1B}[200~\(text)\u{1B}[201~", "\r"])
    let writesA = try await hostA.state().writes
    XCTAssertTrue(writesA.isEmpty, "Fixture A's agents must receive nothing: \(writesA)")

    // A's copy of the session is still idle in the inbox.
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(InboxUITestNavigation.reveal(onA, in: app, startingWith: .towardLater))
    XCTAssertTrue(onA.label.contains("Idle"), onA.label)
    shot(app, "e2e-multihost-3-a-untouched")
  }

  func testBroadcastFreezesBothMachinesAndSkipsOneThatResumes() async throws {
    let app = launchPairedWithA()
    pairB(app)
    for machine in ["Fixture A", "Fixture B"] {
      let target = row(app, "fixture:docs", on: machine)
      XCTAssertTrue(InboxUITestNavigation.reveal(target, in: app, startingWith: .towardLater), machine)
    }
    element(app, "broadcast-open").tap()
    let savedMessages = element(app, "broadcast-saved-messages")
    XCTAssertTrue(savedMessages.waitForExistence(timeout: 5))
    savedMessages.tapWhenReady()
    let status = element(app, "Status?")
    XCTAssertTrue(status.waitForExistence(timeout: 5), "The saved-message menu should offer Status?")
    status.tapWhenReady()
    XCTAssertEqual(element(app, "broadcast-message").value as? String, "Status?")
    app.buttons["Select all matching"].tap()
    let review = element(app, "broadcast-review")
    if !review.isHittable {
      app.swipeUp()
    }
    review.tap()
    XCTAssertTrue(element(app, "broadcast-confirm").waitForExistence(timeout: 5))
    XCTAssertEqual(element(app, "broadcast-confirm").label, "Send to 4")
    XCTAssertTrue(app.staticTexts["Status?"].exists)
    let beforeA = try await hostA.state().writes
    let beforeB = try await hostB.state().writes
    XCTAssertTrue(beforeA.isEmpty && beforeB.isEmpty)
    try await hostA.post("/fixtures/sessions/state", json: ["sessionId": "fixture:docs", "state": "working"])
    element(app, "broadcast-confirm").tap()
    XCTAssertTrue(app.navigationBars["Broadcast results"].waitForExistence(timeout: 20))
    XCTAssertEqual(app.staticTexts.matching(identifier: "broadcast-sent").count, 3)
    XCTAssertEqual(app.staticTexts.matching(identifier: "broadcast-skipped").count, 1)
    let writesA = try await hostA.state().writes
    let writesB = try await hostB.state().writes
    XCTAssertEqual(writesA.map(\.sessionId), ["fixture-herdr:deploy"])
    XCTAssertEqual(Set(writesB.map(\.sessionId)), ["fixture-herdr:deploy", "fixture:docs"])
    XCTAssertEqual(writesB.count, 2)
    XCTAssertTrue((writesA + writesB).allSatisfy { $0.text == "Status?" })
  }

  // MARK: - Helpers

  private func launchPairedWithA() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "NO"] + InboxLaunch.reset + [
      "-TamokPushExplanationDismissed", "YES",
      "-TamokE2EHost", hostA.baseURL.absoluteString,
      "-TamokE2EPairingCode", hostA.code,
    ]
    app.launch()
    XCTAssertTrue(element(app, "session-fixture:auth").waitForExistence(timeout: 20), "paired with Fixture A")
    return app
  }

  /// Settings → Pair another machine → the address and code → the onboarding's last steps → Done.
  private func pairB(_ app: XCUIApplication) {
    element(app, "settings-button").tap()
    XCTAssertTrue(element(app, "settings-pair-another").waitForExistence(timeout: 10))
    element(app, "settings-pair-another").tapWhenReady()
    XCTAssertTrue(element(app, "onboarding-skip-to-pair").waitForExistence(timeout: 10))
    element(app, "onboarding-skip-to-pair").tapWhenReady()
    let address = element(app, "pair-host-field")
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    address.tap()
    address.typeText(hostB.baseURL.absoluteString)
    let code = element(app, "pair-code-field")
    code.tap()
    code.typeText(hostB.code)
    shot(app, "e2e-multihost-0-pair-b")
    element(app, "pair-button").tap()
    // The last steps talk to the machine just paired.
    XCTAssertTrue(app.switches["setting-pushDone"].waitForExistence(timeout: 20), "paired with Fixture B")
    element(app, "onboarding-continue").tap()
    XCTAssertTrue(element(app, "tool-fixture").waitForExistence(timeout: 10))
    element(app, "onboarding-continue").tapWhenReady()
    let done = element(app, "onboarding-done")
    if done.waitForExistence(timeout: 2) {
      done.tapWhenReady()
    } else {
      element(app, "onboarding-continue").tap()
      let skip = element(app, "onboarding-njunis-skip")
      XCTAssertTrue(skip.waitForExistence(timeout: 5))
      skip.tapWhenReady()
    }
  }

  private func row(_ app: XCUIApplication, _ sessionId: String, on host: String) -> XCUIElement {
    let predicate = NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "session-\(sessionId)", host)
    return app.descendants(matching: .any).matching(predicate).firstMatch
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

extension FixtureHost {
  /// The second fixture host (`TAMOK_E2E_HOST_B`, `TAMOK_E2E_CODE_B`), for `FixtureMultiHostE2EUITests`.
  static func secondFromEnvironment(
    _ environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> FixtureHost? {
    guard let host = environment["TAMOK_E2E_HOST_B"], let url = URL(string: host),
          let code = environment["TAMOK_E2E_CODE_B"], !code.isEmpty else { return nil }
    return FixtureHost(baseURL: url, code: code)
  }
}
