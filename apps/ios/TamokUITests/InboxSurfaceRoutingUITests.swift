import XCTest

@MainActor
final class InboxSurfaceRoutingUITests: TimedUITestCase {
  func testWidgetOpensTheRightMachineAndInboxLinkReturnsHome() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    XCTAssertTrue(app.buttons["settings-button"].waitForExistence(timeout: 15))
    try app.open(XCTUnwrap(URL(string: "tamok://inbox?session=demo-mini/d0588371822ae4404b7e29780ed6d197")))
    XCTAssertTrue(app.staticTexts["All 212 e2e tests pass against staging."].waitForExistence(timeout: 15))
    try app.open(XCTUnwrap(URL(string: "tamok://inbox")))
    XCTAssertTrue(app.buttons["settings-button"].waitForExistence(timeout: 15))
  }
}
