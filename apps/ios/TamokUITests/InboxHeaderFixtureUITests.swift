import XCTest

/// Included in scripts/e2e's existing fixture class, so the single-machine bar uses a real fixture connection.
extension FixtureHostE2EUITests {
  func testLargestTextHeaderKeepsSearchBroadcastAndSettingsReachable() {
    let app = launchPaired(arguments: [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ])
    let broadcast = app.buttons["broadcast-open"]
    let settings = app.buttons["settings-button"]
    let search = app.buttons["inbox-search-toggle"]
    let field = app.textFields["inbox-search"]
    XCTAssertTrue(broadcast.waitForExistence(timeout: 15))
    // Broadcast leaves no room for the bar's own Search button: the toolbar's magnifying glass brings an open field
    // back once it has scrolled away. Return puts the keyboard out of the way.
    InboxUITestNavigation.openSearch(app).typeText("\n")
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    let menu = app.descendants(matching: .any)["inbox-group-menu"].firstMatch
    XCTAssertTrue(InboxUITestNavigation.reveal(menu, in: app, startingWith: .towardLater))
    XCTAssertFalse(field.isHittable)
    XCTAssertFalse(app.buttons["inbox-search-reveal"].exists)
    let controls = [
      broadcast, app.buttons["inbox-to-top"], menu,
      app.descendants(matching: .any)["inbox-header-compact"].firstMatch, search, settings,
    ]
    for control in controls {
      XCTAssertTrue(control.isHittable, control.identifier)
    }
    // Native toolbar accessibility frames can encompass more than the visible glass button.
    // Capture the actual bar and exercise the outer controls before revealing search.
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "header-search-accessibility5-broadcast"
    attachment.lifetime = .keepAlways
    add(attachment)
    broadcast.tap()
    let cancel = app.buttons["Cancel"]
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    cancel.tapWhenReady()
    XCTAssertTrue(settings.waitForExistence(timeout: 5))
    settings.tapWhenReady()
    let done = app.buttons["settings-done"]
    XCTAssertTrue(done.waitForExistence(timeout: 5))
    done.tapWhenReady()
    XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Settings has closed before the next tap")
    XCTAssertFalse(field.isHittable)
    search.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(field.isHittable)
  }

  func testSingleMachineHeaderKeepsItsNameAndConnectionSheetAfterScrolling() throws {
    let host = try XCTUnwrap(FixtureHost.fromEnvironment())
    let app = XCUIApplication()
    app.launchArguments = [
      "-TamokDemo", "NO", "-TamokPushExplanationDismissed", "YES",
      "-TamokE2EHost", host.baseURL.absoluteString,
      "-TamokE2EPairingCode", host.code,
    ] + InboxLaunch.reset
    app.launch()

    let banner = app.descendants(matching: .any)["connection-banner"].firstMatch
    XCTAssertTrue(banner.waitForExistence(timeout: 20))
    let live = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'live'"), object: banner)
    XCTAssertEqual(XCTWaiter().wait(for: [live], timeout: 10), .completed)
    let name = try XCTUnwrap(banner.label.split(separator: ",").first.map(String.init))
    XCTAssertFalse(name.isEmpty)
    let inbox = app.scrollViews["inbox"]
    // Start in the list gutter: a centre swipe can land on the Today card's nested scrolling content.
    // The native toolbar can retain an accessibility element even while its compact control is transparent.
    let start = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.9))
    let end = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2))
    ElementReadiness.attempt(3, until: !banner.isHittable) {
      start.press(forDuration: 0.05, thenDragTo: end)
    }
    XCTAssertFalse(banner.isHittable, "the expanded connection must scroll out before opening compact details")
    let compact = app.descendants(matching: .any)["inbox-header-compact"].firstMatch
    XCTAssertTrue(compact.waitForExistence(timeout: 5))
    XCTAssertTrue(compact.isHittable)
    XCTAssertTrue(compact.label.contains(name))
    XCTAssertFalse(compact.label.contains("machines"))
    XCTAssertEqual(compact.value as? String, "live")
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "header-single-machine-scrolled"
    attachment.lifetime = .keepAlways
    add(attachment)

    compact.tap()
    XCTAssertTrue(app.buttons["connection-sheet-done"].waitForExistence(timeout: 5))
    let details = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'connection-banner-' AND label CONTAINS %@", name))
      .firstMatch
    XCTAssertTrue(details.exists)
    app.buttons["connection-sheet-done"].tap()
    XCTAssertTrue(compact.isHittable)
  }
}
