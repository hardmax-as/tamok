import XCTest

@MainActor
final class InboxGroupActionsUITests: TimedUITestCase {
  func testCollapseAndExpandAllStatusGroups() {
    checkActions(mode: "Status")
  }

  func testCollapseAndExpandAllFolders() {
    checkActions(mode: "Folders")
  }

  func testCollapseAndExpandAllRecentGroups() {
    checkActions(mode: "Recent")
  }

  func testCollapseAndExpandAllMachines() {
    checkActions(mode: "Hosts")
  }

  private func checkActions(mode: String) {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset
    app.launch()
    let picker = app.otherElements["inbox-mode-picker"]
    XCTAssertTrue(picker.waitForExistence(timeout: 15))
    select(mode, in: app)

    choose("Collapse all", in: app)
    assertGroups(app, state: "Collapsed")
    XCTAssertEqual(sessionRows(app).count, 0)
    // Setting the same state twice must not toggle the groups back open.
    choose("Collapse all", in: app)
    assertGroups(app, state: "Collapsed")

    select(mode == "Status" ? "Folders" : "Status", in: app)
    choose("Expand all", in: app)
    assertGroups(app, state: "Expanded")
    select(mode, in: app)
    assertGroups(app, state: "Collapsed")

    app.terminate()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.disablePush
    app.launch()
    XCTAssertTrue(picker.waitForExistence(timeout: 15))
    XCTAssertTrue(picker.buttons[mode].isSelected)
    assertGroups(app, state: "Collapsed")

    choose("Expand all", in: app)
    assertGroups(app, state: "Expanded")
    XCTAssertGreaterThan(sessionRows(app).count, 0)
    // Folders includes the normally collapsed "Other folders" group.
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "groups-expanded-\(mode.lowercased())"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func select(_ mode: String, in app: XCUIApplication) {
    let button = app.otherElements["inbox-mode-picker"].buttons[mode]
    let inbox = app.scrollViews["inbox"]
    // Returning to the top exposes the picker without dragging the nested Today pager.
    ElementReadiness.attempt(4, until: button.isHittable) {
      let start = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2))
      let end = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.9))
      start.press(forDuration: 0.05, thenDragTo: end)
    }
    XCTAssertTrue(button.isHittable)
    button.tap()
    let selected = app.otherElements["inbox-mode-picker"].buttons
      .matching(NSPredicate(format: "label == %@ AND selected == true", mode)).firstMatch
    XCTAssertTrue(selected.waitForExistence(timeout: 5), "the mode must change before applying group actions")
  }

  private func choose(_ title: String, in app: XCUIApplication) {
    app.descendants(matching: .any)["inbox-sort-menu"].firstMatch.tap()
    let action = app.buttons[title]
    XCTAssertTrue(action.waitForExistence(timeout: 5))
    action.tapWhenReady()
  }

  private func assertGroups(_ app: XCUIApplication, state: String) {
    let groups = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group-'"))
      .allElementsBoundByIndex
    XCTAssertFalse(groups.isEmpty)
    for group in groups {
      XCTAssertEqual(group.value as? String, state, group.identifier)
    }
  }

  private func sessionRows(_ app: XCUIApplication) -> XCUIElementQuery {
    app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session-'"))
  }
}
