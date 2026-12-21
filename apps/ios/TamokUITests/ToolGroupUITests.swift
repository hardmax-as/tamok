import XCTest

/// Tool groups in the chat (TAM-155), against the demo host. In "Refactor the config parser" (demo-parser) the group
/// that starts with p9 (Edit, then a failing `swift test`) is longer than the screen when expanded: its header stays
/// pinned while the content scrolls under it, a tap on the content collapses it and lands back on the header, and a
/// tap on the selectable log does not.
@MainActor
final class ToolGroupUITests: TimedUITestCase {
  func testTapOnExpandedContentCollapsesAndLandsOnTheHeader() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    let transcript = element(app, "transcript")
    XCTAssertTrue(transcript.waitForExistence(timeout: 10))
    pauseFollowing(app, transcript)
    let header = element(app, "transcript-tool-p9")
    scrollUp(to: header, in: transcript, app)
    header.tapWhenReady()
    let log = element(app, "transcript-tool-result-p10")
    XCTAssertTrue(log.waitForExistence(timeout: 5), "the group expands")
    // A long output starts shortened. Show all of it, so the group is longer than the screen. The transcript runs on
    // under the floating composer, where XCTest still calls the button hittable but a tap reaches the composer.
    let showAll = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show full output'")).firstMatch
    let composerTop = element(app, "session-composer").frame.minY
    let isClear = ElementReadiness.attempt(
      4, until: showAll.waitUntilHittable(timeout: 2) && showAll.frame.maxY < composerTop
    ) {
      transcript.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(isClear, "the button is above the composer")
    showAll.tapWhenReady()
    XCTAssertTrue(showAll.waitForNonExistence(timeout: 5), "the whole output shows")

    // Scroll into the long log: the header stays at the top while the content runs under it.
    let content = element(app, "transcript-tool-content-p9")
    ElementReadiness.attempt(4, until: content.frame.minY < header.frame.maxY - 1) {
      transcript.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(header.waitUntilHittable(timeout: 5), "the header stays on screen")
    XCTAssertLessThan(content.frame.minY, header.frame.maxY - 1, "the content scrolls under the pinned header")
    let pinnedAt = header.frame.minY
    let modeSwitch = sessionModeSwitch(app)
    XCTAssertGreaterThanOrEqual(pinnedAt, modeSwitch.frame.maxY - 1, "the header pins below the session header")
    transcript.swipeUp(velocity: .slow)
    XCTAssertTrue(header.waitUntilSettled())
    XCTAssertEqual(header.frame.minY, pinnedAt, accuracy: 1, "the header stays pinned while the content scrolls")
    shot(app, "tool-group-pinned-header")

    // A tap on the selectable log keeps the group open.
    XCTAssertTrue(log.isHittable)
    log.tap()
    XCTAssertTrue(log.waitForExistence(timeout: 2))
    XCTAssertTrue(log.exists, "a tap on the log does not collapse the group")

    // A tap on the content's margin collapses it and lands back on the header.
    let margin = content.frame
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: margin.maxX - 4, dy: (header.frame.maxY + min(margin.maxY, app.frame.maxY)) / 2)).tap()
    XCTAssertTrue(log.waitForNonExistence(timeout: 5), "a tap on the expanded content collapses the group")
    XCTAssertTrue(header.waitUntilHittable(timeout: 5), "the reader lands back on the group")
    // The header comes back to the top of the transcript, or as near as the content below it allows: this group is
    // close to the end, so the transcript stops at its bottom with the header in view.
    XCTAssertGreaterThanOrEqual(header.frame.minY, pinnedAt - 1, "the header is not under the session header")
    let composer = element(app, "session-composer")
    XCTAssertLessThan(header.frame.maxY, composer.frame.minY, "the header is above the composer")
    shot(app, "tool-group-collapsed-at-header")
  }

  /// Collapses the p6 group (Write, then `swift build`) from its pinned header while the long p9 group below it is
  /// open, so the transcript has room below: the header lands where it was pinned, just under the session header.
  func testCollapseFromThePinnedHeaderLandsBelowTheSessionHeader() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    let transcript = element(app, "transcript")
    XCTAssertTrue(transcript.waitForExistence(timeout: 10))
    pauseFollowing(app, transcript)
    let below = element(app, "transcript-tool-p9")
    scrollUp(to: below, in: transcript, app)
    below.tapWhenReady()
    XCTAssertTrue(element(app, "transcript-tool-result-p10").waitForExistence(timeout: 5))

    let header = element(app, "transcript-tool-p6")
    scrollUp(to: header, in: transcript, app)
    header.tapWhenReady()
    let output = element(app, "transcript-tool-output-p7")
    XCTAssertTrue(output.waitForExistence(timeout: 5), "the group expands")
    XCTAssertTrue(header.waitUntilSettled())

    // Drag the transcript, without a fling, until the header would sit 40 pt above the session header: it pins there
    // instead, and the top of its content runs under it.
    let distance = header.frame.minY - sessionModeSwitch(app).frame.maxY + 40
    let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
    let end = start.withOffset(CGVector(dx: 0, dy: -distance))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
    XCTAssertTrue(header.waitUntilSettled())
    let content = element(app, "transcript-tool-content-p6")
    XCTAssertLessThan(content.frame.minY, header.frame.maxY - 1, "the content runs under the pinned header")
    let pinnedAt = header.frame.minY
    XCTAssertGreaterThanOrEqual(
      pinnedAt, sessionModeSwitch(app).frame.maxY - 1, "the header pins below the session header"
    )

    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: content.frame.maxX - 4, dy: (header.frame.maxY + content.frame.maxY) / 2)).tap()
    XCTAssertTrue(output.waitForNonExistence(timeout: 5), "a tap on the expanded content collapses the group")
    XCTAssertTrue(header.waitUntilSettled())
    XCTAssertTrue(header.isHittable)
    XCTAssertEqual(header.frame.minY, pinnedAt, accuracy: 2, "the header lands where it was pinned")
    shot(app, "tool-group-landed-below-session-header")
  }

  /// Taps the header again to collapse a group whose top is on screen: nothing scrolls.
  func testHeaderTapCollapsesInPlace() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    let transcript = element(app, "transcript")
    XCTAssertTrue(transcript.waitForExistence(timeout: 10))
    pauseFollowing(app, transcript)
    let header = element(app, "transcript-tool-p3")
    scrollUp(to: header, in: transcript, app)
    XCTAssertEqual(header.value as? String, "Collapsed")
    header.tapWhenReady()
    let output = element(app, "transcript-tool-output-p4")
    XCTAssertTrue(output.waitForExistence(timeout: 5))
    XCTAssertTrue(header.waitUntilSettled())
    XCTAssertEqual(header.value as? String, "Expanded")
    let before = header.frame.minY
    header.tap()
    XCTAssertTrue(output.waitForNonExistence(timeout: 5))
    XCTAssertTrue(header.waitUntilSettled())
    XCTAssertEqual(header.value as? String, "Collapsed")
    XCTAssertEqual(header.frame.minY, before, accuracy: 1, "collapsing from the header keeps it where it was")
  }

  /// Scrolls towards older messages until the whole group header is below the floating mode switch. XCTest calls a
  /// header behind the switch hittable, but a tap there reaches the switch.
  private func scrollUp(to header: XCUIElement, in transcript: XCUIElement, _ app: XCUIApplication) {
    for _ in 0 ..< 6 {
      if header.waitUntilHittable(timeout: 2), header.frame.minY >= sessionModeSwitch(app).frame.maxY {
        return
      }
      transcript.swipeDown(velocity: .slow)
    }
    XCTAssertTrue(header.waitUntilHittable(), "the group header is on screen")
    XCTAssertGreaterThanOrEqual(header.frame.minY, sessionModeSwitch(app).frame.maxY, "and clear of the mode switch")
  }

  /// Drags the transcript down a little so it stops following the bottom and the live card stops moving it.
  private func pauseFollowing(_ app: XCUIApplication, _ transcript: XCUIElement) {
    let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
    let end = start.withOffset(CGVector(dx: 0, dy: 90))
    ElementReadiness.attempt(3, until: element(app, "chat-to-bottom").waitUntilHittable(timeout: 3)) {
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    }
  }

  private func launch() -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokAppearance", "light"] + InboxLaunch.reset
    app.launch()
    return app
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// The mode switcher keeps its 44 pt height whether expanded (`detail-mode-picker`) or scroll-minimized
  /// (`detail-mode-compact`).
  private func sessionModeSwitch(_ app: XCUIApplication) -> XCUIElement {
    let switcher = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier IN %@", ["detail-mode-picker", "detail-mode-compact"]))
      .firstMatch
    XCTAssertTrue(switcher.waitForExistence(timeout: 5), "the session mode switcher should be on screen")
    return switcher
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }
}
