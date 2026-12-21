import XCTest

/// End-to-end flow against the in-app demo host (`-TamokDemo YES`): inbox order, transcript, terminal,
/// approving a permission, replying, and answering a question. Every step attaches a screenshot.
/// Phase 1's fixture-mode E2E runs the same flow against `tamok-host --fixtures`.
@MainActor
final class InboxUITests: TimedUITestCase {
  static let inboxOrder = [
    "session-demo-auth", "session-demo-cache", "session-demo-ci", "session-demo-parser", "session-demo-notes",
  ]

  func testDemoFlowFromInboxToApprovalReplyAndQuestion() {
    let app = launch(["-TamokSlowDemoReceipt", "YES"])
    checkInboxOrder(app)
    readTranscript(app)
    showTerminal(app)
    approvePermission(app)
    sendReply(app)
    answerQuestion(app)
  }

  func testEmptyDemoShowsTheInboxHeaderAndRetry() {
    let app = launch(["-TamokDemoEmpty", "YES"])
    let empty = element(app, "inbox-empty")
    let title = empty.descendants(matching: .any)["ascii-empty-title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: ElementReadiness.timeout))
    XCTAssertTrue(title.label.contains("No agents running"), title.label)
    XCTAssertEqual(empty.buttons["retry-button"].label, "Retry")
    XCTAssertTrue(element(app, "wordmark").exists)
  }

  func testDenyAsksForConfirmationFirst() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-auth")
    XCTAssertTrue(element(app, "approval-deny").waitForExistence(timeout: 10))
    element(app, "approval-deny").tap()
    let alert = app.alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.textFields.firstMatch.typeText("Use pnpm instead")
    dismissKeyboardTip(app)
    shot(app, "12-deny-confirm")
    alert.buttons["approval-deny-confirm"].firstMatch.tap()
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Needs you"))
    XCTAssertFalse(element(app, "approval-card").exists)
    shot(app, "13-denied")
  }

  /// The Today card sits above "Needs you"; on its Earnings page today's figure ticks while the demo agents work.
  func testEarningsCardTicksAboveTheInbox() throws {
    let app = launch()
    app.expandTodayIfNeeded()
    let earningsDot = app.buttons["today-card-dot-earnings"]
    XCTAssertTrue(earningsDot.waitForExistence(timeout: 15))
    let todayDot = app.buttons["today-card-dot-today"]
    todayDot.tap()
    XCTAssertTrue(todayDot.isSelected)
    earningsDot.tap()
    app.assertEarningsPageVisible(timeout: 5, "the Earnings page is on screen")
    let card = element(app, "earnings-card")
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    let amounts = app.staticTexts.matching(identifier: "earnings-today")
    let today = amounts.firstMatch
    XCTAssertTrue(element(app, Self.inboxOrder[0]).waitForExistence(timeout: 5))
    XCTAssertLessThan(card.frame.maxY, element(app, Self.inboxOrder[0]).frame.minY, "the card must be on top")
    XCTAssertTrue(element(app, "earnings-rate").exists, "the rate chip shows while agents work")
    XCTAssertTrue(element(app, "earnings-week").exists)
    XCTAssertTrue(element(app, "earnings-month").exists)
    XCTAssertFalse(element(app, "earnings-offline-dot").exists)
    let first = try XCTUnwrap(today.value as? String)
    let ticked = amounts.matching(NSPredicate(format: "value != nil AND value != %@", first)).firstMatch
    XCTAssertTrue(ticked.waitForExistence(timeout: 5), "today's figure must tick")
    shot(app, "00-earnings-card")
    let cardShot = XCTAttachment(screenshot: card.screenshot())
    cardShot.name = "00b-earnings-card-only"
    cardShot.lifetime = .keepAlways
    add(cardShot)
    // The page choice is remembered; leave Today, the default, for the other tests.
    todayDot.tap()
  }

  // MARK: - Steps

  private func checkInboxOrder(_ app: XCUIApplication) {
    XCTAssertTrue(element(app, Self.inboxOrder[0]).waitForExistence(timeout: 15))
    // The earnings card takes the top of the list, so only the first three rows are above the fold.
    let visible = Self.inboxOrder.prefix(3)
    let tops = visible.map { element(app, $0).frame.minY }
    XCTAssertEqual(tops, tops.sorted(), "inbox rows are not in needs-you-first order")
    // Two demo machines (TAM-55): one compact pill each.
    for (id, name) in [("demo-mbp", "Robin's MacBook Pro"), ("demo-mini", "Mac mini")] {
      let live = NSPredicate(format: "label BEGINSWITH %@", "\(name), Live · demo")
      let isLive = XCTNSPredicateExpectation(predicate: live, object: element(app, "connection-pill-\(id)"))
      XCTAssertEqual(XCTWaiter().wait(for: [isLive], timeout: 10), .completed, name)
    }
    shot(app, "01-inbox")
    // The working and idle sessions sit below the fold, in that order.
    element(app, "inbox").swipeUp()
    let parser = element(app, "session-demo-parser")
    let last = element(app, "session-demo-notes")
    XCTAssertTrue(last.waitForExistence(timeout: 5))
    XCTAssertTrue(parser.exists)
    XCTAssertTrue(element(app, "uncertain-demo-parser").exists, "heuristic status must be marked uncertain")
    XCTAssertGreaterThan(parser.frame.minY, element(app, Self.inboxOrder[2]).frame.minY)
    XCTAssertGreaterThan(last.frame.minY, parser.frame.minY)
    shot(app, "01b-inbox-scrolled")
    element(app, "inbox").swipeDown()
  }

  private func readTranscript(_ app: XCUIApplication) {
    InboxUITestNavigation.openSession(app, "demo-auth")
    XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 10))
    let message = app.staticTexts["Now I'll run the test suite to confirm the fix."]
    XCTAssertTrue(message.waitForExistence(timeout: 10))
    checkMessagesAreSpokenOnce(app, message)
    XCTAssertTrue(element(app, "approval-card").exists)
    XCTAssertTrue(app.staticTexts["npm test -- --watch=false"].exists, "the full command must show before the buttons")
    shot(app, "02-chat-with-approval")
    // Tool calls stay collapsed until tapped.
    XCTAssertFalse(element(app, "transcript-tool-output-a6").exists)
    element(app, "transcript-tool-a6").tap()
    XCTAssertTrue(element(app, "transcript-tool-output-a6").waitForExistence(timeout: 5))
    shot(app, "03-tool-expanded")
  }

  /// With accessibility active, as under VoiceOver: a message is its text and then its time, and no text in the chat
  /// has itself as its value.
  private func checkMessagesAreSpokenOnce(_ app: XCUIApplication, _ message: XCUIElement) {
    let time = message.value as? String ?? ""
    XCTAssertTrue(time.hasPrefix("Finished "), "the reply's value is its time: \(time)")
    func repeated(in element: XCUIElementSnapshot) -> [String] {
      let own = !element.label.isEmpty && element.value as? String == element.label ? [element.label] : []
      return own + element.children.flatMap(repeated)
    }
    do {
      XCTAssertEqual(try repeated(in: element(app, "transcript").snapshot()), [], "text that VoiceOver reads twice")
    } catch {
      XCTFail("no snapshot of the transcript: \(error)")
    }
  }

  private func showTerminal(_ app: XCUIApplication) {
    app.buttons["Terminal"].tap()
    XCTAssertTrue(element(app, "terminal-screen").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "terminal-caption").exists)
    shot(app, "04-terminal")
    app.buttons["Chat"].tap()
    XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 5))
  }

  private func approvePermission(_ app: XCUIApplication) {
    element(app, "approval-allow").tap()
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Working", timeout: 5))
    shot(app, "05-allowed-working")
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Done"))
    XCTAssertFalse(element(app, "approval-card").exists)
    XCTAssertTrue(app.staticTexts["All 48 tests pass. The redirect loop is fixed."].waitForExistence(timeout: 5))
    shot(app, "06-done")
  }

  private func sendReply(_ app: XCUIApplication) {
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("Please add a regression test too")
    dismissKeyboardTip(app)
    XCTAssertFalse(element(app, "composer-preview").exists)
    shot(app, "07-composer-single-line")
    element(app, "composer-send").tap()
    XCTAssertTrue(element(app, "delivery-sending").waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Please add a regression test too"].waitForExistence(timeout: 5))
    let reply = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Got it:")).firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 10))
    let match = NSPredicate(format: "label == %@", "Please add a regression test too")
    XCTAssertEqual(app.staticTexts.matching(match).count, 1)
    shot(app, "08-reply")
  }

  private func answerQuestion(_ app: XCUIApplication) {
    app.navigationBars.buttons.element(boundBy: 0).tap()
    InboxUITestNavigation.revealSession(app, "demo-cache")
    shot(app, "09-inbox-after")
    InboxUITestNavigation.openSession(app, "demo-cache")
    XCTAssertTrue(element(app, "approval-choice-1").waitForExistence(timeout: 10))
    shot(app, "10-question")
    element(app, "approval-choice-1").tap()
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Done"))
    XCTAssertFalse(element(app, "approval-card").exists)
    XCTAssertTrue(app.staticTexts["SQLite"].waitForExistence(timeout: 5))
    shot(app, "11-question-answered")
  }

  func testCompactionSummaryIsCollapsedAndQueuedMessageIsMarked() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-notes")
    let transcript = element(app, "transcript")
    XCTAssertTrue(transcript.waitForExistence(timeout: 10))
    let note = element(app, "transcript-note-n0")
    let picker = element(app, "detail-mode-picker")
    for _ in 0 ..< 4 {
      // The transcript opens at the bottom and extends underneath the session header.
      let header = picker.exists ? picker : app.navigationBars.firstMatch
      if note.exists, note.frame.minY >= header.frame.maxY {
        break
      }
      transcript.swipeDown()
    }
    XCTAssertTrue(note.waitForExistence(timeout: 10))
    XCTAssertFalse(element(app, "transcript-note-text-n0").exists, "The summary must start collapsed")
    XCTAssertFalse(element(app, "transcript-user-n0").exists, "A compaction summary is never a user message")
    XCTAssertEqual(transcript.staticTexts.matching(identifier: "transcript-user-n1q").count, 1)
    // TAM-184: n1q was already read by the agent; still-waiting queued messages are covered by SendNowUITests.
    XCTAssertFalse(
      element(app, "transcript-queued").exists,
      "A message the agent already read is an ordinary user message"
    )
    shot(app, "20-compaction-collapsed")
    note.tap()
    XCTAssertTrue(element(app, "transcript-note-text-n0").waitForExistence(timeout: 5))
    shot(app, "21-compaction-expanded")
  }

  // MARK: - Helpers

  private func launch(_ extraArguments: [String] = []) -> XCUIApplication {
    continueAfterFailure = false
    return ReusableDemo.launch(extraArguments)
  }

  /// iOS shows a one-time "slide to type" keyboard tip on a fresh simulator; it is not part of the app.
  private func dismissKeyboardTip(_ app: XCUIApplication) {
    let tip = app.buttons["Continue"]
    if tip.exists {
      // A coordinate tap: the tip can be torn down by interruption handling between lookup and tap,
      // which fails an element tap ("no longer valid after interruption handling").
      tip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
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

  private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 10) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }
}
