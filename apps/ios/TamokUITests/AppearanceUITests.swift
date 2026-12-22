import XCTest

/// Changes the appearance through Settings and checks both live scenes again after relaunch.
@MainActor
final class AppearanceUITests: TimedUITestCase {
  static let daggry = "daggry #eef2f4"
  static let polarnatt = "polarnatt #0b1016"

  override func setUp() {
    continueAfterFailure = false
  }

  func testTheAppearanceSwitchDrivesTokensAndBothGlassScenes() {
    var app = launch()
    let probe = element(app, "mood-backdrop")
    XCTAssertTrue(probe.waitForExistence(timeout: 10))
    let wasLight = probe.value as? String == Self.daggry
    let dark = (option: "Dark", mood: Self.polarnatt)
    let light = (option: "Light", mood: Self.daggry)
    let first = wasLight ? dark : light
    let second = wasLight ? light : dark
    for (option, expected) in [first, second] {
      choose(option, in: app)
      expectMood(expected, in: app)
    }

    // The override survives relaunch.
    app.terminate()
    app = launch()
    expectMood(second.mood, in: app)

    element(app, "settings-button").tap()
    revealAppearance(in: app)
    XCTAssertTrue(app.segmentedControls["settings-appearance"].buttons[second.option].isSelected)
    let system = app.segmentedControls["settings-appearance"].buttons["System"]
    XCTAssertTrue(system.waitForExistence(timeout: 5))
    system.tapWhenReady()
    XCTAssertTrue(system.waitUntil("selected == YES"), "System is selected again")
    element(app, "settings-done").tap()
  }

  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    // No -TamokAppearance here: it would pin the mood over the setting.
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    // The glass scene is the Today card's, which starts collapsed.
    app.expandTodayIfNeeded()
    return app
  }

  /// The lazy Settings form creates appearance buttons as they scroll into view.
  private func revealAppearance(_ option: String = "System", in app: XCUIApplication) {
    let button = app.segmentedControls["settings-appearance"].buttons[option]
    XCTAssertTrue(element(app, "settings-done").waitForExistence(timeout: 5))
    ElementReadiness.attempt(8, until: button.exists && button.isHittable) {
      app.collectionViews.firstMatch.swipeUp(velocity: .slow)
    }
  }

  private func choose(_ option: String, in app: XCUIApplication) {
    element(app, "settings-button").tap()
    revealAppearance(option, in: app)
    let button = app.segmentedControls["settings-appearance"].buttons[option]
    // The form can still be moving after the scroll that revealed it, and a tap then is lost.
    button.tapWhenReady()
    XCTAssertTrue(button.isSelected || button.waitUntil("selected == YES"), "Settings committed the appearance choice")
    let done = element(app, "settings-done")
    done.tap()
    XCTAssertTrue(done.waitForNonExistence(timeout: ElementReadiness.timeout))
  }

  private func expectMood(_ value: String, in app: XCUIApplication) {
    for id in ["mood-backdrop", "mood-glass"] {
      let probes = app.descendants(matching: .any).matching(identifier: id)
      // Wait for the value in the query itself. CI can spend most of a five-second predicate wait
      // fetching one accessibility snapshot after relaunch, even while the scene already has the right mood.
      let expected = probes.matching(NSPredicate(format: "value == %@", value)).firstMatch
      XCTAssertTrue(
        expected.waitForExistence(timeout: 15),
        "\(id) shows \(value); observed \(probes.allElementsBoundByIndex.map { String(describing: $0.value) })"
      )
    }
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
