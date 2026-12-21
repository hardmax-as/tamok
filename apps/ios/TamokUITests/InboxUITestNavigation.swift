import XCTest

enum InboxUITestNavigation {
  enum Direction: Equatable {
    case towardLater
    case towardHeader
  }

  @MainActor static func reveal(
    _ target: XCUIElement,
    in app: XCUIApplication,
    startingWith initialDirection: Direction,
    requiresHitTesting: Bool = true
  ) -> Bool {
    let inbox = app.scrollViews["inbox"]
    let anchor = scrollAnchor(in: app)
    var direction = initialDirection

    for _ in 0 ..< 2 {
      var previousY = anchor?.frame.minY
      var stalled = 0
      for _ in 0 ..< 8 {
        if isRevealed(target, in: inbox, requiresHitTesting: requiresHitTesting) {
          return true
        }
        dragInbox(inbox, toward: direction)
        if isRevealed(target, in: inbox, requiresHitTesting: requiresHitTesting) {
          return true
        }
        let currentY = anchor?.frame.minY
        if let currentY, let previousY {
          stalled = abs(currentY - previousY) < 1 ? stalled + 1 : 0
          if stalled == 2 {
            break
          }
        }
        previousY = currentY
      }
      direction = direction == .towardLater ? .towardHeader : .towardLater
    }
    return isRevealed(target, in: inbox, requiresHitTesting: requiresHitTesting)
  }

  @MainActor private static func scrollAnchor(in app: XCUIApplication) -> XCUIElement? {
    for id in ["today-disclosure", "today-card", "connection-banner", "connection-pills", "usage-strip"] {
      let candidate = app.descendants(matching: .any)[id].firstMatch
      if candidate.exists {
        return candidate
      }
    }
    return nil
  }

  @MainActor private static func dragInbox(_ inbox: XCUIElement, toward direction: Direction) {
    let startOffset = direction == .towardLater ? 0.9 : 0.6
    let endOffset = direction == .towardLater ? 0.2 : 0.9
    let start = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startOffset))
    let end = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endOffset))
    start.press(forDuration: 0.05, thenDragTo: end)
  }

  /// Scrolls to the session's row, opens it and waits for the session view.
  @MainActor static func openSession(
    _ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let row = revealSession(app, id, file: file, line: line)
    // Tap the top-left title region so rows with a PR badge on line 2–3 open the session instead of the PR sheet.
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.2)).tap()
    XCTAssertTrue(
      app.descendants(matching: .any)["session-status"].firstMatch.waitForExistence(timeout: 10),
      "session-\(id) should open", file: file, line: line
    )
  }

  /// Scrolls until the session's row can be tapped, and returns it. The inbox is lazy: a row below the fold is not in
  /// the accessibility hierarchy at all, so never wait for one to exist before scrolling. What can be waited for is
  /// the first row, which shows that the host's sessions have arrived.
  @discardableResult
  @MainActor static func revealSession(
    _ app: XCUIApplication, _ id: String, startingWith direction: Direction = .towardLater,
    file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    let anyRow = app.scrollViews["inbox"].buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session-'"))
    XCTAssertTrue(anyRow.firstMatch.waitForExistence(timeout: 20), "the inbox lists sessions", file: file, line: line)
    let row = app.descendants(matching: .any)["session-\(id)"].firstMatch
    XCTAssertTrue(
      reveal(row, in: app, startingWith: direction), "session-\(id) should scroll into the inbox viewport",
      file: file, line: line
    )
    XCTAssertTrue(row.isHittable, "session-\(id) should be visible after scrolling", file: file, line: line)
    return row
  }

  /// Search is behind the toolbar's magnifying glass. Opens the field, which takes the keyboard focus, and returns it.
  @discardableResult
  @MainActor static func openSearch(
    _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    let field = app.textFields["inbox-search"]
    XCTAssertFalse(field.exists, "search starts closed", file: file, line: line)
    app.buttons["inbox-search-toggle"].tapWhenReady(file: file, line: line)
    XCTAssertTrue(field.waitUntilHittable(), "the magnifying glass opens the search field", file: file, line: line)
    return field
  }

  @MainActor private static func isRevealed(
    _ target: XCUIElement,
    in inbox: XCUIElement,
    requiresHitTesting: Bool
  ) -> Bool {
    if requiresHitTesting {
      return target.isHittable
    }
    return target.exists && !target.frame.isEmpty && target.frame.intersects(inbox.frame)
  }
}
