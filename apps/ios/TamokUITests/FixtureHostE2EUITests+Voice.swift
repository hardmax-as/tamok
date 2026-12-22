import XCTest

extension FixtureHostE2EUITests {
  func testInlineDictationKeepsDraftLocalUntilSendAndReadsReplyInChat() async throws {
    let app = launchPaired(arguments: ["-TamokFixtureVoice"])
    open(app, "fixture:docs")
    element(app, "session-view-menu").tap()
    let readToggle = app.buttons["Read replies aloud"]
    XCTAssertTrue(readToggle.waitForExistence(timeout: 5))
    readToggle.tapWhenReady()

    let composer = element(app, "session-composer")
    composer.buttons["composer-voice"].tap()
    let field = element(app, "composer-field")
    let filled = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", "List the routes."),
      object: field
    )
    await fulfillment(of: [filled], timeout: 5)

    let before = try await host.state()
    XCTAssertTrue(before.writes.isEmpty)
    composer.buttons["composer-send"].tap()

    let stop = app.buttons["voice-stop-reading"]
    XCTAssertTrue(stop.waitForExistence(timeout: 15))
    stop.tap()
    XCTAssertFalse(stop.exists)

    let writes = try await host.state().writes
    XCTAssertEqual(writes.count, 1)
    XCTAssertEqual(writes.first?.sessionId, "fixture:docs")
    XCTAssertEqual(writes.first?.ptyInput, ["\u{1B}[200~List the routes.\u{1B}[201~", "\r"])
  }
}
