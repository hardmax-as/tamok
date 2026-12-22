import UIKit
import XCTest

/// The navigation modes, pinned sessions, favourite repos and the sort control (TAM-22, TAM-43) on the demo host:
/// webshop (with a logo) and api with worktrees, docs, the idle infra repo and the Notes folder.
@MainActor
final class InboxViewsUITests: TimedUITestCase {
  func testStatusFolderAndRecentModes() {
    let beforeLaunch = Date()
    let app = launch()
    let picker = app.otherElements["inbox-mode-picker"]
    XCTAssertTrue(element(app, "group-status-Needs you").waitForExistence(timeout: 15))

    picker.buttons["Folders"].tap()
    let api = element(app, "group-repo:/Users/demo/dev/api")
    revealHittable(api, in: app, startingWith: .towardLater)
    let cache = element(app, "worktree-/Users/demo/dev/api/.worktrees/cache")
    revealIntersecting(cache, in: app, startingWith: .towardLater)
    XCTAssertTrue(cache.exists, "repo → worktree")
    let webshop = element(app, "repo-logo-webshop")
    revealIntersecting(webshop, in: app, startingWith: .towardLater)
    XCTAssertTrue(webshop.waitForExistence(timeout: 5), "webshop's logo from the host")
    let docs = element(app, "repo-monogram-docs")
    revealIntersecting(docs, in: app, startingWith: .towardLater)
    XCTAssertTrue(docs.exists)
    revealHittable(api, in: app, startingWith: .towardHeader)
    XCTAssertTrue(api.label.contains("1 waiting · 1 working"))
    let idle = element(app, "idle-/Users/demo/dev/infra")
    revealHittable(idle, in: app, startingWith: .towardLater)
    XCTAssertTrue(idle.exists, "an idle repo is a quick entry point")
    let start = element(app, "idle-start-/Users/demo/dev/infra")
    revealHittable(start, in: app, startingWith: .towardLater)
    XCTAssertTrue(start.isEnabled, "the start sheet is available")
    XCTAssertTrue(element(app, "idle-start-hint").exists)

    revealHittable(picker.buttons["Folders"], in: app, startingWith: .towardHeader)
    picker.buttons["Recent"].tap()
    let recent = element(app, "group-recent-0")
    revealHittable(recent, in: app, startingWith: .towardLater)
    // The demo dates the notes two hours before launch. The run can cross midnight or the two-hour cutoff.
    let expectedGroups = [beforeLaunch, Date()].map { now in
      Calendar.current.isDate(now.addingTimeInterval(-7200), inSameDayAs: now) ? "group-recent-2" : "group-recent-3"
    }
    let notes = element(app, "session-demo-notes")
    revealHittable(notes, in: app, startingWith: .towardLater)
    let notesGroup = expectedGroups.map { element(app, $0) }.first { $0.exists }
    XCTAssertNotNil(notesGroup, "the two-hour-old notes have a calendar group")
    XCTAssertTrue(notes.exists)
  }

  func testAgentMenuAndRowLabelsAtAccessibilitySize() {
    let app = launch([
      "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraLarge.rawValue,
    ])
    let picker = app.buttons["inbox-mode-picker"]
    XCTAssertTrue(picker.waitForExistence(timeout: 15))
    picker.tap()
    app.buttons["Agents"].tapWhenReady()
    let codex = element(app, "group-agent-Codex")
    revealHittable(codex, in: app, startingWith: .towardLater)
    XCTAssertTrue(codex.exists)
    let row = element(app, "session-demo-ci")
    revealHittable(row, in: app, startingWith: .towardLater)
    XCTAssertTrue(row.label.contains("Codex"))
  }

  func testTallTodayScrollsTheInboxFromInsideTheCard() {
    let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
    let inbox = app.scrollViews["inbox"]
    let today = element(app, "today-card")
    app.expandTodayIfNeeded()
    let start = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
    let end = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    XCTAssertTrue(today.frame.contains(start.screenPoint), "the drag must begin inside the visible Today card")
    let initialTop = today.frame.minY
    start.press(forDuration: 0.05, thenDragTo: end)
    XCTAssertLessThan(today.frame.minY, initialTop - 20, "the outer inbox must scroll when dragging over Today")

    let parser = element(app, "session-demo-parser")
    XCTAssertTrue(InboxUITestNavigation.reveal(parser, in: app, startingWith: .towardLater))
    XCTAssertTrue(parser.isHittable, "a lower session row should be reachable after the Today drag")
  }

  func testPinFromALongPressAndFromTheSessionHeader() {
    let app = launch()
    let notes = element(app, "session-demo-notes")
    revealHittable(notes, in: app, startingWith: .towardLater)
    XCTAssertTrue(notes.waitUntilHittable())
    notes.press(forDuration: 1.0)
    tapPinMenuAction("Pin", in: app)
    let pinnedGroup = element(app, "group-pinned")
    revealHittable(pinnedGroup, in: app, startingWith: .towardHeader)
    XCTAssertTrue(pinnedGroup.exists)
    XCTAssertEqual(pinnedGroup.value as? String, "Expanded")
    assertPinnedNotesCanBeUnpinned(in: app, group: pinnedGroup)

    let ci = element(app, "session-demo-ci")
    revealHittable(ci, in: app, startingWith: .towardHeader)
    InboxUITestNavigation.openSession(app, "demo-ci")
    let headerPin = element(app, "session-pin-button")
    // Toolbar buttons drop their accessibility value; the label says what a tap does.
    XCTAssertTrue(headerPin.waitUntil("exists == true AND label == %@", "Pin"))
    headerPin.tapWhenReady()
    XCTAssertTrue(headerPin.waitUntil("label == %@", "Unpin"))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    // The Pinned group says it for its rows, so they carry no pin badge of their own.
    let pinnedCI = app.buttons.matching(identifier: "session-demo-ci")
      .matching(NSPredicate(format: "value == %@", "Pinned")).firstMatch
    revealIntersecting(pinnedCI, in: app, startingWith: .towardHeader)
    XCTAssertTrue(pinnedCI.exists)

    // Pinned sessions lead every mode.
    revealHittable(app.otherElements["inbox-mode-picker"].buttons["Folders"], in: app, startingWith: .towardHeader)
    app.otherElements["inbox-mode-picker"].buttons["Folders"].tap()
    let pinnedRow = element(app, "session-demo-ci")
    let auth = element(app, "session-demo-auth")
    revealHittable(app.otherElements["inbox-mode-picker"].buttons["Folders"], in: app, startingWith: .towardHeader)
    revealHittable(pinnedRow, in: app, startingWith: .towardHeader)
    XCTAssertEqual(pinnedRow.value as? String, "Pinned")
    let scrollAnchor = element(app, "today-disclosure")
    let pinnedDocumentY = pinnedRow.frame.minY - scrollAnchor.frame.minY
    shot(app, "views-pinned")
    revealHittable(auth, in: app, startingWith: .towardLater)
    let firstRepoDocumentY = auth.frame.minY - scrollAnchor.frame.minY
    XCTAssertLessThan(pinnedDocumentY, firstRepoDocumentY, "the pinned session precedes the first active repo row")

    // The sticky header can cover a row that XCTest still reports as hittable.
    revealHittable(app.otherElements["inbox-mode-picker"].buttons["Folders"], in: app, startingWith: .towardHeader)
    revealHittable(pinnedRow, in: app, startingWith: .towardHeader)
    XCTAssertTrue(pinnedRow.waitUntilHittable())
    let rowCenter = pinnedRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    XCTAssertGreaterThan(rowCenter.screenPoint.y, app.navigationBars.firstMatch.frame.maxY)
    XCTAssertTrue(app.scrollViews["inbox"].frame.contains(rowCenter.screenPoint))
    rowCenter.press(forDuration: 1.0)
    tapPinMenuAction("Unpin", in: app)
    XCTAssertTrue(pinnedGroup.waitForNonExistence(timeout: 5), "unpinning the last session removes the pinned group")
    XCTAssertFalse(pinnedCI.exists)
  }

  func testSortIsRememberedAndTintedWhenNotTheDefault() {
    let app = launch()
    let sort = element(app, "inbox-sort-menu")
    XCTAssertTrue(sort.waitForExistence(timeout: 15))
    XCTAssertEqual(sort.value as? String, "Last active")
    sort.tap()
    XCTAssertTrue(app.buttons["Name A–Z"].waitForExistence(timeout: 5))
    app.buttons["Name A–Z"].tapWhenReady()
    XCTAssertEqual(sort.value as? String, "Name A–Z")
    shot(app, "views-sort-name")

    // Remembered: launch again without overriding the sort.
    app.terminate()
    let again = XCUIApplication()
    again.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.disablePush
    again.launch()
    XCTAssertTrue(element(again, "inbox-sort-menu").waitForExistence(timeout: 15))
    XCTAssertEqual(element(again, "inbox-sort-menu").value as? String, "Name A–Z")
    element(again, "inbox-sort-menu").tap()
    again.buttons["Last active"].tapWhenReady()
    XCTAssertEqual(element(again, "inbox-sort-menu").value as? String, "Last active")
  }

  func testGroupsCollapseAndFavouritesGoOnTop() {
    let app = launch()
    app.otherElements["inbox-mode-picker"].buttons["Folders"].tap()
    let docs = element(app, "group-repo:/Users/demo/dev/docs")
    revealHittable(docs, in: app, startingWith: .towardLater)
    XCTAssertTrue(docs.exists)
    docs.tap()
    XCTAssertEqual(docs.value as? String, "Collapsed")
    let notes = element(app, "session-demo-notes")
    XCTAssertTrue(notes.waitForNonExistence(timeout: 5), "a collapsed group hides its rows")
    docs.tap()
    revealHittable(notes, in: app, startingWith: .towardLater)
    XCTAssertTrue(notes.waitForExistence(timeout: 5))

    let star = element(app, "favourite-/Users/demo/dev/docs")
    revealHittable(star, in: app, startingWith: .towardHeader)
    star.tap()
    // Favouriting moves the group to the top of the lazy list, so its star can leave the loaded rows until the inbox
    // scrolls back up. Read it there.
    let api = element(app, "group-repo:/Users/demo/dev/api")
    revealHittable(app.otherElements["inbox-mode-picker"].buttons["Folders"], in: app, startingWith: .towardHeader)
    XCTAssertTrue(star.waitUntil("value == %@", "Favourite"), "the star should show the repo as a favourite")
    XCTAssertTrue(docs.waitUntilHittable(), "the favourited repo should return to the visible top")
    XCTAssertTrue(api.waitUntilHittable(), "the next repo group should be visible for the ordering check")
    XCTAssertLessThan(docs.frame.minY, api.frame.minY)
    shot(app, "views-favourite")
  }

  // MARK: - Helpers

  private func launch(_ extra: [String] = []) -> XCUIApplication {
    continueAfterFailure = false
    return ReusableDemo.launch(extra)
  }

  private func revealHittable(
    _ target: XCUIElement,
    in app: XCUIApplication,
    startingWith direction: InboxUITestNavigation.Direction
  ) {
    XCTAssertTrue(InboxUITestNavigation.reveal(target, in: app, startingWith: direction))
    XCTAssertTrue(target.isHittable, "\(target.identifier) should be hittable after scrolling")
  }

  private func revealIntersecting(
    _ target: XCUIElement,
    in app: XCUIApplication,
    startingWith direction: InboxUITestNavigation.Direction
  ) {
    XCTAssertTrue(InboxUITestNavigation.reveal(target, in: app, startingWith: direction, requiresHitTesting: false))
    XCTAssertTrue(target.exists, "\(target.identifier) should intersect the inbox viewport")
  }

  private func assertPinnedNotesCanBeUnpinned(in app: XCUIApplication, group: XCUIElement) {
    let pinnedRows = app.buttons.matching(NSPredicate(format: "value == %@", "Pinned"))
    let pinnedIDs = (0 ..< pinnedRows.count).map { pinnedRows.element(boundBy: $0).identifier }
      .filter { $0.hasPrefix("session-") }.sorted()
    XCTAssertEqual(pinnedIDs, ["session-demo-notes"], "only Notes should be in the pinned section")
    let notesRows = app.buttons.matching(identifier: "session-demo-notes")
    let pinnedNotesRow = (0 ..< notesRows.count).map { notesRows.element(boundBy: $0) }.first {
      $0.isHittable && ($0.value as? String) == "Pinned" && $0.frame.minY >= group.frame.maxY
    }
    XCTAssertNotNil(pinnedNotesRow, "the visible Notes row below the pinned header exposes its pinned state")
    guard let pinnedNotesRow else { return }
    XCTAssertTrue(pinnedNotesRow.waitUntilHittable())
    pinnedNotesRow.press(forDuration: 1.0)
    tapPinMenuAction("Unpin", in: app)
    XCTAssertTrue(group.waitForNonExistence(timeout: 5), "unpinning Notes removes the empty pinned group")
  }

  private func tapPinMenuAction(_ label: String, in app: XCUIApplication) {
    let action = app.buttons.matching(identifier: "pin-action").matching(NSPredicate(format: "label == %@", label))
      .firstMatch
    XCTAssertTrue(action.waitUntilHittable(), "the context menu should offer \(label)")
    let frame = action.frame
    // Tap the presented menu without asking XCTest to scroll its source row into view again.
    let window = app.windows.firstMatch
    window.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)).tap()
    XCTAssertTrue(
      app.buttons["pin-action"].waitForNonExistence(timeout: ElementReadiness.timeout),
      "the context menu should close after choosing \(label)"
    )
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}

extension InboxViewsUITests {
  func testDragFolderAboveAnotherFolder() {
    let app = launch()
    let folders = app.otherElements["inbox-mode-picker"].buttons["Folders"]
    XCTAssertTrue(folders.waitForExistence(timeout: 15))
    folders.tap()
    let sort = element(app, "inbox-sort-menu")
    sort.tap()
    app.buttons["Name A–Z"].tapWhenReady()
    sort.tap()
    app.buttons["Collapse all"].tapWhenReady()
    let api = element(app, "group-repo:/Users/demo/dev/api")
    let docs = element(app, "group-repo:/Users/demo/dev/docs")
    revealHittable(docs, in: app, startingWith: .towardLater)
    XCTAssertTrue(api.isHittable)
    XCTAssertGreaterThan(docs.frame.midY, api.frame.midY)
    docs.press(forDuration: 1, thenDragTo: api, withVelocity: .slow, thenHoldForDuration: 0.5)
    let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      MainActor.assumeIsolated { docs.frame.midY < api.frame.midY }
    }, object: nil)
    XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 5), .completed)

    app.terminate()
    app.launchArguments = ["-TamokDemo", "YES"]
    app.launch()
    revealHittable(api, in: app, startingWith: .towardLater)
    XCTAssertLessThan(docs.frame.midY, api.frame.midY)
  }
}

extension InboxViewsUITests {
  /// The demo has four active sessions: two that need the user (auth, cache) and one working (parser) on the first
  /// machine, and the working homelab session on the Mac mini; the failed CI run and the idle notes are not active.
  func testActiveFilterShowsOnlyActiveSessionsComposesAndIsRemembered() {
    let app = launch()
    let filter = element(app, "inbox-active-filter")
    XCTAssertTrue(filter.waitForExistence(timeout: 15))
    XCTAssertEqual(filter.label, "Active, 4 sessions")
    XCTAssertEqual(filter.value as? String, "Filter off")
    let notes = element(app, "session-demo-notes")
    revealHittable(notes, in: app, startingWith: .towardLater)

    revealHittable(filter, in: app, startingWith: .towardHeader)
    filter.tap()
    XCTAssertTrue(filter.waitUntil("value == %@", "Filter on"))
    XCTAssertTrue(notes.waitForNonExistence(timeout: 5), "an idle session leaves the list")
    XCTAssertFalse(element(app, "session-demo-ci").exists, "a failed session is not active")
    XCTAssertTrue(element(app, "inbox-active-filter-clear").exists)
    let parser = element(app, "session-demo-parser")
    revealHittable(parser, in: app, startingWith: .towardLater)
    shot(app, "active-filter-on")

    // Composes with grouping: the folder view keeps the active rows and drops repos without them.
    let folders = app.otherElements["inbox-mode-picker"].buttons["Folders"]
    revealHittable(folders, in: app, startingWith: .towardHeader)
    folders.tap()
    revealHittable(parser, in: app, startingWith: .towardLater)
    XCTAssertFalse(element(app, "idle-/Users/demo/dev/infra").exists, "no idle entry points while filtered")
    XCTAssertFalse(element(app, "group-repo:/Users/demo/dev/docs").exists, "a repo without active rows drops out")

    // Remembered: launch again without resetting the inbox views.
    app.terminate()
    let again = XCUIApplication()
    again.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.disablePush
    again.launch()
    let remembered = element(again, "inbox-active-filter")
    XCTAssertTrue(remembered.waitForExistence(timeout: 15))
    XCTAssertEqual(remembered.value as? String, "Filter on")
    let parserAgain = element(again, "session-demo-parser")
    revealIntersecting(parserAgain, in: again, startingWith: .towardLater)
    XCTAssertFalse(element(again, "session-demo-notes").exists)

    // One tap on Clear shows every session again.
    let clear = element(again, "inbox-active-filter-clear")
    revealHittable(clear, in: again, startingWith: .towardHeader)
    clear.tap()
    XCTAssertTrue(remembered.waitUntil("value == %@", "Filter off"))
    XCTAssertFalse(clear.exists)
    let notesAgain = element(again, "session-demo-notes")
    revealHittable(notesAgain, in: again, startingWith: .towardLater)
    XCTAssertTrue(notesAgain.exists)
  }
}
