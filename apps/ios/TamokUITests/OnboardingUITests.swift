import UIKit
import XCTest

/// The onboarding (TAM-50) in demo mode: welcome, install with "waiting for your
/// Mac…", pair, notifications with the Mac's toggles, tools with a hook install that shows the files first and
/// needs a second tap, the Today card's page, then Settings mirroring it. `-TamokOnboarding YES` starts it
/// whatever is stored; `-TamokOnboardingDemo YES` finds and pairs with the in-app demo host (nothing leaves the
/// Simulator).
@MainActor
final class OnboardingUITests: TimedUITestCase {
  private let demoHost = "demo.test"

  override func setUp() {
    continueAfterFailure = false
  }

  func testOnboardingPairsConfiguresTheHostAndOpensTheInbox() {
    let app = launch(appearance: "light")
    welcomeInstallAndPair(app)
    notificationsAndTools(app)
    todayAndSettings(app)
  }

  func testWelcomeScrollsTheLastBenefitAboveTheFixedButtons() {
    let app = launch(appearance: "light", extra: [
      "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraLarge.rawValue,
    ])
    let footer = element(app, "onboarding-continue")
    let benefit = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Only your own Mac")).firstMatch
    XCTAssertTrue(footer.waitForExistence(timeout: 5))
    for _ in 0 ..< 5 {
      if benefit.exists, benefit.frame.maxY <= footer.frame.minY {
        break
      }
      app.scrollViews.firstMatch.swipeUp()
    }
    XCTAssertTrue(benefit.isHittable)
    XCTAssertLessThanOrEqual(benefit.frame.maxY, footer.frame.minY)
    XCTAssertTrue(element(app, "try-demo-button").isHittable)
  }

  /// The demo stays one tap away on the first page.
  func testTheDemoIsOneTapFromTheWelcome() {
    let app = launch(appearance: "dark")
    // The welcome page fades in; a tap before it has settled can miss the button.
    let tryDemo = element(app, "try-demo-button")
    tryDemo.tapWhenReady()
    XCTAssertTrue(element(app, "onboarding-welcome").waitForNonExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: ElementReadiness.timeout))
  }

  private func welcomeInstallAndPair(_ app: XCUIApplication) {
    // 1. Welcome
    XCTAssertTrue(element(app, "onboarding-welcome").waitForExistence(timeout: 15))
    XCTAssertEqual(element(app, "wordmark").label, "Tamok")
    XCTAssertTrue(element(app, "try-demo-button").exists)
    element(app, "onboarding-continue").tap()

    // 2. Install, then wait for the Mac
    XCTAssertTrue(element(app, "install-steps").waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "install-steps").label.contains("Local Host Setup"), "the Workspace setup path")
    XCTAssertFalse(element(app, "install-steps").label.contains("git clone"), "no repository access needed")
    let reachability = app.descendants(matching: .any).matching(identifier: "host-reachability")
    let waiting = reachability.matching(NSPredicate(format: "label CONTAINS 'Waiting for your Mac'")).firstMatch
    XCTAssertTrue(waiting.waitForExistence(timeout: 5))
    let address = app.textFields["install-host-field"]
    address.tap()
    address.typeText(demoHost)
    let found = reachability.matching(NSPredicate(format: "label CONTAINS 'Found tamok-host'")).firstMatch
    XCTAssertTrue(found.waitForExistence(timeout: 10))
    element(app, "onboarding-continue").tap()

    // 3. Pair
    let code = element(app, "pair-code-field")
    XCTAssertTrue(code.waitForExistence(timeout: 5))
    code.tap()
    code.typeText("DEMO2345")
    element(app, "pair-button").tap()
  }

  private func notificationsAndTools(_ app: XCUIApplication) {
    // 4. Notifications: the Mac's toggles save on the host
    let done = app.switches["setting-pushDone"]
    XCTAssertTrue(done.waitForExistence(timeout: 15), "the Mac's notification settings load")
    XCTAssertTrue(app.switches["setting-pushPreview"].exists)
    XCTAssertTrue(app.switches["setting-pushLimits"].exists)
    XCTAssertTrue(app.switches["setting-pushCI"].exists)
    XCTAssertEqual(done.value as? String, "0")
    tapSwitch(done)
    XCTAssertTrue(waitFor(done, "value == '1'"), "done notifications saved on the Mac")
    element(app, "onboarding-continue").tap()

    // 5. Tools: what the Mac has, connected ones, hints, and a hook install in two taps
    XCTAssertTrue(element(app, "tool-tailscale-connected").waitForExistence(timeout: 10), "This Mac comes first")
    XCTAssertTrue(element(app, "tool-gh-connected").exists)
    XCTAssertTrue(element(app, "tool-opencode-hint").exists, "OpenCode is not on the demo Mac")
    XCTAssertTrue(element(app, "tool-claude-hooks-connected").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "tool-kitty-hint").exists, "kitty needs an opt-in")
    XCTAssertTrue(app.staticTexts["See what your agents earn."].exists, "the quiet Njunis line")
    element(app, "tool-codex-hooks-install").tap()
    XCTAssertTrue(element(app, "hook-plan-confirm").waitForExistence(timeout: 10), "the files are shown first")
    XCTAssertTrue(element(app, "hook-plan-file-codex").label.contains("~/.codex/hooks.json"))
    XCTAssertFalse(element(app, "tool-codex-hooks-connected").exists, "nothing changed before the second tap")
    element(app, "hook-plan-confirm").tap()
    XCTAssertTrue(element(app, "tool-codex-hooks-connected").waitForExistence(timeout: 10))
    element(app, "onboarding-continue").tapWhenReady()
  }

  private func todayAndSettings(_ app: XCUIApplication) {
    // 6. The Today card's page, then the optional Njunis step (TAM-152)
    XCTAssertTrue(element(app, "today-page-earnings").waitForExistence(timeout: 5))
    element(app, "today-page-earnings").tapWhenReady()
    element(app, "onboarding-continue").tapWhenReady()
    XCTAssertTrue(element(app, "onboarding-njunis").waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "onboarding-njunis-install").exists)
    element(app, "onboarding-njunis-skip").tap()
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: 10))
    app.expandTodayIfNeeded()
    XCTAssertTrue(waitFor(element(app, "today-card-dot-earnings"), "selected == true"))

    // Settings mirrors it on the machine's own screen (TAM-55): the saved toggle, the installed hooks, devices;
    // the page goes back to Today.
    element(app, "settings-button").tap()
    XCTAssertTrue(element(app, "settings-pair-another").waitForExistence(timeout: 10))
    element(app, "settings-host-demo-mbp").tapWhenReady()
    let hostSettings = element(app, "host-settings-demo-mbp")
    XCTAssertTrue(hostSettings.waitForExistence(timeout: 10), "the selected machine's settings open")
    // The form is lazy: rows below the fold exist only once scrolled to.
    let done = app.switches["setting-pushDone"]
    XCTAssertTrue(done.waitForExistence(timeout: 10))
    scroll(app, to: done)
    XCTAssertEqual(done.value as? String, "1")
    scroll(app, to: element(app, "tool-codex-hooks-connected"))
    scroll(app, to: element(app, "njunis-install-button"))
    scroll(app, to: element(app, "device-revoke-demo-ipad"))
    // The machine screen's own back button: the inbox's bar under the sheet has buttons too.
    app.navigationBars["Robin's MacBook Pro"].buttons.element(boundBy: 0).tap()
    XCTAssertTrue(hostSettings.waitForNonExistence(timeout: 5), "Back removes the machine's settings view")
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Back returns to Settings")
    let pairAnother = element(app, "settings-pair-another")
    XCTAssertTrue(pairAnother.waitForExistence(timeout: 10))
    XCTAssertTrue(pairAnother.isHittable, "the Settings machine list is visible")
    XCTAssertTrue(element(app, "settings-done").isHittable, "the Settings destination is interactive")
    let today = app.segmentedControls["settings-today-page"].buttons["Today"]
    scroll(app, to: today)
    today.tap()
    element(app, "settings-done").tapWhenReady()
    XCTAssertTrue(waitFor(element(app, "today-card-dot-today"), "selected == true"))
  }

  private func launch(appearance: String, extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["TAMOK_TEST_REACHABLE_DEMO_HOST"] = demoHost
    app.launchArguments = [
      "-TamokOnboarding", "YES", "-TamokOnboardingDemo", "YES", "-TamokDemo", "NO",
      "-TamokAppearance", appearance,
      // "Not now" on the Njunis step is remembered, and would hide the step the next time on this Simulator.
      "-njunisInvitationHidden", "NO",
    ] + InboxLaunch.reset + extra
    app.launch()
    return app
  }

  /// Swipes the settings form up until `target` is on screen, and fails when it never is. Checks the frame
  /// instead of `isHittable`, which records a failure for rows whose activation point is not ready yet.
  private func scroll(_ app: XCUIApplication, to target: XCUIElement) {
    let form = app.collectionViews.firstMatch
    ElementReadiness.attempt(8, until: onScreen(app, target)) {
      form.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(onScreen(app, target), "\(target) is not on screen")
  }

  private func onScreen(_ app: XCUIApplication, _ target: XCUIElement) -> Bool {
    guard target.exists else { return false }
    let frame = target.frame
    let window = app.windows.firstMatch.frame
    return !frame.isEmpty && frame.minY >= window.minY + 90 && frame.maxY <= window.maxY - 20
  }

  /// Taps the switch itself at the row's trailing edge (a tap on the label may land on the text).
  private func tapSwitch(_ element: XCUIElement) {
    element.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
  }

  private func waitFor(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 5) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
