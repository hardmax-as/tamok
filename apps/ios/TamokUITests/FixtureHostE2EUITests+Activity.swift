import XCTest

extension FixtureHostE2EUITests {
  func testFixtureHostKeepsLiveActivityPushOff() {
    let app = launchPaired()
    XCTAssertTrue(app.launchArguments.contains("-TamokDisablePushRegistration"))
    element(app, "settings-button").tapWhenReady()
    let machine = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings-host-")).firstMatch
    machine.tapWhenReady()
    let start = app.buttons["Start Live Activity"]
    XCTAssertTrue(start.waitForExistence(timeout: 10))
    XCTAssertFalse(start.isEnabled)
  }
}
