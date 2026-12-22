import XCTest

@MainActor
final class PullRequestUITests: TimedUITestCase {
  func testBadgesOpenThePullRequestAndItsChecks() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    let running = element(app, "pr-demo-auth")
    XCTAssertTrue(running.waitForExistence(timeout: 15))
    XCTAssertTrue(
      element(app, "session-demo-auth").label.contains("Claude wants to run: npm test -- --watch=false")
    )
    XCTAssertTrue(running.label.contains("checks running"))
    XCTAssertTrue(element(app, "pr-demo-cache").label.contains("checks passing"))
    let failing = element(app, "pr-demo-ci")
    XCTAssertTrue(failing.label.contains("checks failing, 2 checks"))
    show(failing, in: app)
    failing.tap()
    XCTAssertTrue(element(app, "pr-sheet").waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "pr-author").waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Improve checkout reliability"].exists)
    XCTAssertTrue(element(app, "pr-open-github").exists)
    XCTAssertEqual(element(app, "pr-author").label, "Author: @octocat")
    XCTAssertEqual(element(app, "pr-branches").label, "main ← fix/checkout")
    XCTAssertEqual(element(app, "pr-review").label, "Changes requested")
    XCTAssertEqual(element(app, "pr-labels").label, "Labels: bug, iOS")
    show(app.staticTexts["Unit tests"].firstMatch, in: app)
    XCTAssertTrue(app.staticTexts["· 120 s"].exists)
    let more = element(app, "pr-description-more")
    show(more, in: app)
    XCTAssertFalse(element(app, "pr-description").label.contains("End of the description."))
    more.tap()
    XCTAssertTrue(element(app, "pr-description").label.contains("End of the description."))
    app.buttons["Done"].tap()
    XCTAssertTrue(running.waitForExistence(timeout: 5))
    let draft = element(app, "pr-demo-parser")
    show(draft, in: app)
    XCTAssertTrue(draft.label.contains("draft"))
    XCTAssertLessThan(draft.frame.height, 26, "The PR number stays on one line beside the subagent badge")
    let merged = element(app, "pr-demo-notes")
    show(merged, in: app)
    XCTAssertTrue(merged.label.contains("merged"))
  }

  private func show(_ element: XCUIElement, in app: XCUIApplication) {
    ElementReadiness.attempt(6, until: element.isHittable) {
      app.swipeUp()
    }
    XCTAssertTrue(element.isHittable)
  }

  private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }
}
