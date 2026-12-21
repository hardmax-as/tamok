import XCTest

/// Messages whose answer never reached the phone.
extension FixtureHostE2EUITests {
  /// The host types the message but answers after the app's request timeout. The bubble settles by itself, and the
  /// message is typed once.
  func testAMessageWhoseAnswerIsLostSettlesAsDeliveredWithoutATap() async throws {
    try await host.post("/fixtures/delay-next-text", json: ["seconds": "14"])
    let app = launchPaired(arguments: ["-liveTyping", "NO"])
    let text = "Add the missing examples."
    try sendToDocs(text, in: app)
    XCTAssertTrue(element(app, "delivery-sending").waitForExistence(timeout: 5))
    XCTAssertTrue(element(app, "delivery-checking").waitForExistence(timeout: 12))
    XCTAssertTrue(element(app, "delivery-delivered").waitForExistence(timeout: 20))
    XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", text)).count, 1)
    keepScreenshot(app, "e2e-delivery-settled")
    let writes = try await host.state().writes
    XCTAssertEqual(writes.map(\.text), [text])
  }

  /// The host restarts while it holds the message, so nothing can say what happened. The app says so, and sends the
  /// message again only after the warning is accepted.
  func testAMessageTheHostForgotIsUnknownUntilTheUserSendsItAgain() async throws {
    try await host.post("/fixtures/delay-next-text", json: ["seconds": "30"])
    let app = launchPaired(arguments: ["-liveTyping", "NO"])
    let text = "Add the missing examples."
    try sendToDocs(text, in: app)
    XCTAssertTrue(element(app, "delivery-sending").waitForExistence(timeout: 5))
    try await restartHost()
    XCTAssertTrue(element(app, "delivery-unknown").waitForExistence(timeout: 40))
    keepScreenshot(app, "e2e-delivery-unknown")
    let before = try await host.state().writes
    XCTAssertTrue(before.isEmpty, "looking up the receipt sends nothing")
    let sendAgain = element(app, "delivery-send-again")
    XCTAssertGreaterThanOrEqual(sendAgain.frame.height, 44)
    sendAgain.tapWhenReady()
    element(app, "delivery-send-again-confirm").tapWhenReady()
    XCTAssertTrue(element(app, "delivery-delivered").waitForExistence(timeout: 15))
    let writes = try await host.state().writes
    XCTAssertEqual(writes.map(\.text), [text])
  }

  private func keepScreenshot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func sendToDocs(_ text: String, in app: XCUIApplication) throws {
    open(app, "fixture:docs")
    let field = element(app, "composer-field")
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText(text)
    dismissKeyboardTip(app)
    element(app, "composer-send").tapWhenReady()
  }
}
