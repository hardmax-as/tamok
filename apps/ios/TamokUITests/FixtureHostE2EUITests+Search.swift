import XCTest

extension FixtureHostE2EUITests {
  func testSearchOffersResumeOnlyAfterSelectingAnArchivedConversation() async throws {
    let app = launchPaired()
    let before = try await host.state().audit.filter { $0.kind == "resumeSession" && $0.result == "ok" }.count
    InboxUITestNavigation.openSearch(app)
    let search = app.buttons["inbox-search-history"]
    XCTAssertTrue(search.waitForExistence(timeout: 15))
    search.tapWhenReady()
    let query = app.textFields["session-search-query"]
    query.tapWhenReady()
    query.typeText("checkout receipt")
    let result = app.buttons["session-search-result-0"]
    waitForSearchResult(result, in: app)
    let dismissKeyboard = app.buttons["session-search-hide-keyboard"]
    if dismissKeyboard.isHittable {
      dismissKeyboard.tap()
    }
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "iphone-session-search"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    result.tapWhenReady()
    let resume = app.buttons["session-search-resume"]
    XCTAssertTrue(resume.waitForExistence(timeout: 12))
    let pending = try await resumeCount()
    XCTAssertEqual(pending, before)
    resume.tapWhenReady()
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 20))
    let completed = try await resumeCount()
    XCTAssertEqual(completed, before + 1)
  }

  private func waitForSearchResult(_ result: XCUIElement, in app: XCUIApplication) {
    // A busy host can return an incomplete first page while it indexes the fixture in the background.
    let refresh = app.buttons["Refresh results"]
    let response = app.buttons.matching(NSPredicate(
      format: "identifier == %@ OR label == %@", "session-search-result-0", "Refresh results"
    )).firstMatch
    let deadline = Date().addingTimeInterval(45)
    while deadline.timeIntervalSinceNow > 0, response.waitForExistence(timeout: deadline.timeIntervalSinceNow) {
      if result.exists {
        return
      }
      if refresh.isHittable {
        refresh.tap()
      }
    }
    XCTFail("The archived checkout conversation did not appear after refreshing incomplete search results.")
  }

  private func resumeCount() async throws -> Int {
    try await host.state().audit.filter { $0.kind == "resumeSession" && $0.result == "ok" }.count
  }
}
