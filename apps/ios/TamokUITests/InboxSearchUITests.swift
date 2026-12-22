import XCTest

@MainActor
final class InboxSearchUITests: TimedUITestCase {
  func testHiddenSearchCanBeRevealedAndFocusedWithoutLosingTheQuery() {
    let app = launch()
    let field = app.textFields["inbox-search"]
    let reveal = app.buttons["inbox-search-reveal"]
    XCTAssertFalse(reveal.exists)
    search("e", in: app)
    XCTAssertEqual(field.value as? String, "e")
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Return closes the keyboard")

    XCTAssertTrue(InboxUITestNavigation.reveal(reveal, in: app, startingWith: .towardLater))
    XCTAssertFalse(field.isHittable, "The search field must have scrolled out of view")
    XCTAssertEqual(reveal.label, "Search sessions")
    XCTAssertGreaterThanOrEqual(reveal.frame.width + 0.0001, 44)
    XCTAssertGreaterThanOrEqual(reveal.frame.height + 0.0001, 44)
    XCTAssertLessThanOrEqual(reveal.frame.maxX, app.buttons["settings-button"].frame.minX)
    reveal.tap()

    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(field.isHittable)
    XCTAssertEqual(field.value as? String, "e")
    XCTAssertTrue(reveal.waitForNonExistence(timeout: 5))
    field.typeText("x")
    XCTAssertEqual(field.value as? String, "ex")
  }

  func testSearchByTitleRepositoryAndWorktreeInFolders() {
    let app = launch()
    let folders = app.otherElements["inbox-mode-picker"].buttons["Folders"]
    folders.tap()
    let api = element("group-repo:/Users/demo/dev/api", in: app)
    let worktree = element("worktree-/Users/demo/dev/api/.worktrees/cache", in: app)
    let cache = element("session-demo-cache", in: app)
    let parser = element("session-demo-parser", in: app)

    search("config parser", in: app)
    XCTAssertTrue(api.waitForExistence(timeout: 5))
    XCTAssertTrue(parser.waitForExistence(timeout: 5))
    XCTAssertFalse(cache.exists)

    search("API", in: app)
    XCTAssertTrue(InboxUITestNavigation.reveal(cache, in: app, startingWith: .towardLater))
    XCTAssertTrue(worktree.exists)
    XCTAssertTrue(api.label.contains("2 agents"))

    search(".worktrees/cache", in: app)
    XCTAssertTrue(worktree.waitForExistence(timeout: 5))
    XCTAssertTrue(cache.exists)
    XCTAssertTrue(api.label.contains("1 agent"))
    XCTAssertFalse(parser.exists)

    search("missing-fixture", in: app)
    XCTAssertTrue(element("inbox-search-empty", in: app).waitForExistence(timeout: 5))
    XCTAssertFalse(api.exists)
    clear(in: app)
    XCTAssertTrue(api.waitForExistence(timeout: 5))
    XCTAssertTrue(api.label.contains("2 agents"))
    XCTAssertTrue(folders.isSelected)
    XCTAssertFalse(element("inbox-search-empty", in: app).exists)
  }

  func testSearchRespectsCollapsedStatusAndSelectedSort() {
    let app = launch()
    let sort = element("inbox-sort-menu", in: app)
    sort.tap()
    app.buttons["Name A–Z"].tapWhenReady()
    let waiting = element("group-status-Needs you", in: app)
    XCTAssertTrue(InboxUITestNavigation.reveal(waiting, in: app, startingWith: .towardLater))
    waiting.tap()

    search("webshop", in: app)
    XCTAssertEqual(waiting.value as? String, "Collapsed")
    XCTAssertTrue(waiting.label.contains("1 waiting"))
    XCTAssertFalse(element("session-demo-auth", in: app).exists)
    XCTAssertTrue(element("session-demo-ci", in: app).waitForExistence(timeout: 5))

    clear(in: app)
    XCTAssertEqual(waiting.value as? String, "Collapsed")
    XCTAssertTrue(waiting.label.contains("2 waiting"))
    XCTAssertEqual(sort.value as? String, "Name A–Z")
  }

  func testScrollingDismissesTheSearchKeyboardAndKeepsTheFilter() {
    let app = launch()
    let field = typeFilter(in: app)
    let keyboard = app.keyboards.firstMatch
    // Start in the list, above the keyboard suggestion bar.
    let start = keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
      .withOffset(CGVector(dx: 0, dy: -96))
    start.press(forDuration: 0.1, thenDragTo: keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "demo")
  }

  func testSearchKeyDismissesTheKeyboardAndClearTakesOneTap() {
    let app = launch()
    let field = typeFilter(in: app)
    app.keyboards.buttons["Search"].tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "demo")
    clear(in: app)
  }

  func testTappingOutsideSearchDismissesTheKeyboard() {
    let app = launch()
    let field = typeFilter(in: app)
    // The margin beside the search row belongs to the inbox, outside the entire field and its clear button.
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 8, dy: field.frame.midY)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "demo")
  }

  private func typeFilter(in app: XCUIApplication) -> XCUIElement {
    let field = app.textFields["inbox-search"]
    field.tap()
    field.typeText("demo")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    return field
  }

  private func launch() -> XCUIApplication {
    continueAfterFailure = false
    let app = ReusableDemo.launch()
    InboxUITestNavigation.openSearch(app)
    return app
  }

  private func search(_ text: String, in app: XCUIApplication) {
    let field = app.textFields["inbox-search"]
    XCTAssertTrue(InboxUITestNavigation.reveal(field, in: app, startingWith: .towardHeader))
    if app.buttons["inbox-search-clear"].exists {
      clear(in: app)
    }
    field.tap()
    field.typeText(text + "\n")
  }

  private func clear(in app: XCUIApplication) {
    let clear = app.buttons["inbox-search-clear"]
    XCTAssertTrue(InboxUITestNavigation.reveal(clear, in: app, startingWith: .towardHeader))
    clear.tap()
    XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
  }

  private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }
}
