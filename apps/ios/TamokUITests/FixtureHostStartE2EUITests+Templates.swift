import XCTest

extension FixtureHostStartE2EUITests {
  func testBriefTemplateSurvivesRelaunchAndStartsOnlyAfterConfirmation() async throws {
    let host = try await templateFixture()
    let before = try await host.state()
    let app = launch(host)
    startButton(in: app).tapWhenReady()
    let brief = element(app, "start-brief")
    let choose = element(app, "start-templates")
    let form = startForm(in: app)
    let original = "First step\nSecond step"
    reveal(brief, in: form)
    brief.tap()
    brief.typeText(original)
    // "Choose template" sits right above the brief, which the keyboard keeps in view: tap it, never scroll for it.
    choose.tapWhenReady()
    app.buttons["Review changes"].tapWhenReady()
    app.alerts.buttons["Cancel"].tapWhenReady()
    closeTemplates(in: app)
    XCTAssertEqual(brief.value as? String, original)

    choose.tapWhenReady()
    let name = saveAndEditTemplate(in: app, seededWith: original)
    app.terminate()
    app.launch()
    startButton(in: app).tapWhenReady()
    // The start sheet presents again after the relaunch: wait for it before looking for its rows.
    XCTAssertTrue(element(app, "start-sheet").waitUntilSettled())
    reveal(choose, in: startForm(in: app))
    choose.tapWhenReady()
    app.buttons[name].tapWhenReady()
    XCTAssertTrue(element(app, "templates-cancel").waitForNonExistence(timeout: ElementReadiness.timeout))
    XCTAssertEqual(brief.value as? String, original + ".")
    // The draft stays editable, even after deleting its source template.
    choose.tapWhenReady()
    app.buttons["Edit " + name].tapWhenReady()
    app.buttons["Delete template"].tapWhenReady()
    app.alerts.buttons["Delete"].tapWhenReady()
    XCTAssertTrue(app.buttons[name].waitForNonExistence(timeout: ElementReadiness.timeout))
    closeTemplates(in: app)
    append(" Next", to: brief)
    let prompt = original + ". Next"
    XCTAssertEqual(brief.value as? String, prompt)
    capture(app, "tam-28-start-draft")
    let confirm = element(app, "start-confirm")
    reveal(confirm, in: startForm(in: app))
    try await assertNoRequests(host, since: before)
    confirmAndRead(prompt, in: app, button: confirm)
    let audit = try await host.state().audit.dropFirst(before.audit.count)
    XCTAssertEqual(audit.filter { $0.kind == "startSession" }.map(\.result), ["requested", "ok"])
    XCTAssertFalse(audit.contains { $0.kind == "sendText" })
  }

  func testSlashCommandKeepsCancelledDraftAndSendsOnlyTheEditedText() async throws {
    let host = try await templateFixture()
    let before = try await host.state()
    let app = launch(host)
    InboxUITestNavigation.openSession(app, "fixture:docs")
    let field = element(app, "composer-field")
    field.tap()
    let original = "Keep this\nsecond line"
    field.typeText(original)
    if app.buttons["Continue"].exists {
      app.buttons["Continue"].tap()
    }
    app.staticTexts["Done. The OpenAPI file now documents every route."].tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    openChatTemplates(app)
    element(app, "templates-cancel").tap()
    XCTAssertEqual(field.value as? String, original)
    openChatTemplates(app)
    capture(app, "tam-28-chat-templates")
    app.buttons["Help"].tapWhenReady()
    app.alerts.buttons["Cancel"].tapWhenReady()
    element(app, "templates-cancel").tapWhenReady()
    XCTAssertEqual(field.value as? String, original)
    openChatTemplates(app)
    app.buttons["Help"].tapWhenReady()
    app.alerts.buttons["Replace"].tapWhenReady()
    XCTAssertEqual(field.value as? String, "/help")
    XCTAssertTrue(element(app, "templates-cancel").waitForNonExistence(timeout: 5))
    field.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    append(" topics", to: field)
    let intended = "/help topics"
    XCTAssertEqual(field.value as? String, intended)
    app.staticTexts["Done. The OpenAPI file now documents every route."].tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    capture(app, "tam-28-chat-draft")
    try await assertNoRequests(host, since: before)
    element(app, "composer-send").tap()
    XCTAssertTrue(element(app, "delivery-delivered").waitForExistence(timeout: 15))
    let state = try await host.state()
    let writes = state.writes.dropFirst(before.writes.count)
    XCTAssertEqual(writes.map(\.sessionId), ["fixture:docs"])
    XCTAssertEqual(writes.map(\.text), [intended])
    let audit = state.audit.dropFirst(before.audit.count)
    XCTAssertEqual(audit.filter { $0.kind == "sendText" }.map(\.result), ["requested", "ok"])
    XCTAssertFalse(audit.contains { $0.kind == "startSession" })
  }

  private func saveAndEditTemplate(in app: XCUIApplication, seededWith original: String) -> String {
    let name = "Fixture " + String(UUID().uuidString.prefix(8))
    app.buttons["New template"].tap()
    element(app, "template-name").tap()
    element(app, "template-name").typeText(name)
    XCTAssertEqual(element(app, "template-text").value as? String, original)
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
    app.buttons["Edit " + name].tapWhenReady()
    append(".", to: element(app, "template-text"))
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
    return name
  }

  private func templateFixture() async throws -> FixtureHost {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else { throw XCTSkip("Run through scripts/e2e") }
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
    return host
  }

  private func assertNoRequests(_ host: FixtureHost, since before: FixtureHost.State) async throws {
    let current = try await host.state()
    XCTAssertEqual(current.writes.count, before.writes.count)
    XCTAssertFalse(current.audit.dropFirst(before.audit.count).contains {
      ["startSession", "resumeSession", "sendText"].contains($0.kind)
    })
  }

  private func openChatTemplates(_ app: XCUIApplication) {
    element(app, "composer-attach").tap()
    // The menu is still opening when its items exist, and a tap then is lost.
    element(app, "composer-templates").tapWhenReady()
  }

  private func append(_ text: String, to field: XCUIElement) {
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.9)).tap()
    field.typeText(text)
  }

  /// Scrolls `container` up until `target` is hittable. It drags the form or list itself and only upward: a downward
  /// drag on the start sheet once its form is at the top dismisses the sheet, which a swipe on the whole app did
  /// whenever XCTest took longer than the wait to call a visible row hittable. With the keyboard up the drag starts in
  /// the list's upper part: at the centre it lands in the brief's text editor, which then scrolls its own text instead
  /// of the form. Reads hittability only once the sheet or list has stopped moving: a query during the start sheet's
  /// presentation recorded "Activation point invalid".
  private func reveal(_ target: XCUIElement, in container: XCUIElement) {
    let keyboard = XCUIApplication().keyboards.firstMatch
    let reached = ElementReadiness.attempt(6, until: target.waitUntilHittable(timeout: 3)) {
      if keyboard.exists {
        let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        let end = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
      } else {
        container.swipeUp()
      }
    }
    XCTAssertTrue(reached || target.waitUntilHittable())
  }

  /// The start sheet's form, the list that `reveal` scrolls.
  private func startForm(in app: XCUIApplication) -> XCUIElement {
    element(app, "start-sheet").collectionViews.firstMatch
  }

  /// Cancels the template picker and waits until its sheet has gone, so the start sheet underneath is
  /// interactive again before the next tap.
  private func closeTemplates(in app: XCUIApplication) {
    let cancel = element(app, "templates-cancel")
    cancel.tapWhenReady()
    XCTAssertTrue(cancel.waitForNonExistence(timeout: ElementReadiness.timeout))
  }

  private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
