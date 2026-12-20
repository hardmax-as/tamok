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

  @MainActor static func openSession(_ app: XCUIApplication, _ id: String) {
    let row = app.descendants(matching: .any)["session-\(id)"].firstMatch
    XCTAssertTrue(app.descendants(matching: .any)["session-demo-auth"].firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(reveal(row, in: app, startingWith: .towardLater), "session-\(id) should load into the inbox viewport")
    XCTAssertTrue(row.isHittable, "session-\(id) should be visible after scrolling")
    // Tap the top-left title region so rows with a PR badge on line 2–3 open the session instead of the PR sheet.
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.2)).tap()
    XCTAssertTrue(app.descendants(matching: .any)["session-status"].firstMatch.waitForExistence(timeout: 10))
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
