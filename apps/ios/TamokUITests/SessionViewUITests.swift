import CryptoKit
import XCTest

/// The session view against the in-app demo host (`-TamokDemo YES`): the live card (TAM-16), the stop button
/// (TAM-17), the keys sheet (TAM-33), follow the bottom (TAM-40) and back after a push (TAM-41).
/// "Refactor the config parser" (demo-parser) is the working Codex session; its screen grows a line every
/// 1.2 s while it works.
@MainActor
final class SessionViewUITests: TimedUITestCase {
  // MARK: TAM-16

  func testLiveCardShowsTheWorkingAgentsScreen() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    let card = element(app, "live-card")
    XCTAssertTrue(card.waitForExistence(timeout: 10), "a working session shows the live card")
    XCTAssertTrue(element(app, "live-card-activity").label.hasPrefix("Working…"))
    let lines = element(app, "live-card-lines")
    // Collapsed by default: only the activity line shows until the user taps.
    XCTAssertFalse(lines.exists, "the live card starts collapsed")
    // While the transcript follows the bottom, every streamed line moves the card, so a tap can land where the
    // toggle was a moment before. Pause following with a short drag first, as a reader would; the card stays on
    // screen and holds still.
    let start = element(app, "transcript").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
    let end = start.withOffset(CGVector(dx: 0, dy: 90))
    ElementReadiness.attempt(3, until: element(app, "chat-to-bottom").waitUntilHittable(timeout: 3)) {
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    element(app, "live-card-toggle").tapWhenReady()
    XCTAssertTrue(lines.waitForExistence(timeout: 5))
    let first = lines.label
    XCTAssertTrue(ElementReadiness.wait(timeout: 60) {
      guard lines.exists else { return false }
      let next = lines.label
      return next != first && (next.contains("Running cargo test") || next.contains("Reading src/config"))
    }, "the expanded card shows new terminal output")
    shot(app, "30-live-card")
    // The reply and screen lines can exceed the viewport. A user drag pauses follow-bottom before the tap;
    // XCTest's automatic scroll-to-visible does not, so the toggle can move away again before it is tapped.
    // While following, a height change snaps back to the bottom, and the demo updates the live lines every
    // tick, so a drag that meets an update is undone: drag again, as a user would, until following pauses.
    let transcript = element(app, "transcript")
    let toBottom = element(app, "chat-to-bottom")
    transcript.swipeDown(velocity: .slow)
    ElementReadiness.attempt(3, until: toBottom.waitUntilHittable(timeout: 3)) {
      transcript.swipeDown(velocity: .slow)
    }
    XCTAssertTrue(toBottom.waitUntilHittable(timeout: 10), "a drag up pauses follow-bottom")
    element(app, "live-card-toggle").tap()
    XCTAssertTrue(lines.waitForNonExistence(timeout: 5), "collapsing hides the lines")
    shot(app, "31-live-card-collapsed")
    element(app, "live-card-toggle").tap()
    XCTAssertTrue(lines.waitForExistence(timeout: 5))
  }

  /// TAM-44: the demo host streams the reply a sentence per tick, as Claude Code's MessageDisplay hook does. The
  /// card shows it as plain text growing in place, collapsed or not; the screen lines stay behind the tap.
  func testLiveCardStreamsTheReplyAsItIsWritten() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    XCTAssertTrue(element(app, "live-card").waitForExistence(timeout: 10), "a working session shows the live card")
    let reply = element(app, "live-card-reply")
    XCTAssertTrue(reply.waitForExistence(timeout: 5), "the reply shows while the card is collapsed")
    XCTAssertFalse(element(app, "live-card-lines").exists, "the screen lines wait for a tap")
    XCTAssertTrue(reply.label.hasPrefix("The lexer now owns tokenising"))
    // A sentence arrives every 1.2 s; on a slow run the whole reply may already be there.
    let first = reply.label
    XCTAssertTrue(waitForFinalDemoSentence(reply), "the reply grows to its end")
    XCTAssertTrue(reply.label.hasPrefix(first), "streamed text is appended, never rewritten")
    shot(app, "30b-live-card-reply")
    element(app, "live-card-toggle").tap()
    XCTAssertTrue(element(app, "live-card-lines").waitForExistence(timeout: 5), "a tap adds the screen lines")
    XCTAssertTrue(reply.exists, "the reply stays above them")
    element(app, "live-card-toggle").tap()
  }

  // MARK: TAM-17

  func testStopInterruptsTheAgentThenSendsTheText() throws {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    XCTAssertTrue(element(app, "composer-stop").waitForExistence(timeout: 10), "stop shows while the agent works")
    XCTAssertEqual(element(app, "composer-stop").label, "Stop the agent")
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("Keep the old API")
    dismissKeyboardTip(app)
    XCTAssertEqual(element(app, "composer-stop").label, "Stop the agent and send")
    shot(app, "32-stop-and-send")
    element(app, "composer-stop").tap()
    let interrupted = app.staticTexts["Interrupted by user"]
    let sent = app.staticTexts["Keep the old API"]
    XCTAssertTrue(interrupted.waitForExistence(timeout: 5))
    XCTAssertTrue(sent.waitForExistence(timeout: 5))
    // Both positions from one snapshot: the chat still scrolls the new rows in, so two reads can disagree.
    let transcript = try element(app, "transcript").snapshot()
    let stopped = try XCTUnwrap(transcript.frame(ofText: "Interrupted by user"))
    let arrived = try XCTUnwrap(transcript.frame(ofText: "Keep the old API"))
    XCTAssertLessThan(stopped.minY, arrived.minY, "the agent stops before the text arrives")
    let done = app.descendants(matching: .any).matching(identifier: "session-status")
      .matching(NSPredicate(format: "label == 'Done'")).firstMatch
    XCTAssertTrue(done.waitForExistence(timeout: 10))
    XCTAssertFalse(element(app, "composer-stop").exists, "no stop button once the agent is done")
    shot(app, "33-stopped-and-sent")
  }

  // MARK: TAM-33

  func testKeysSheetSendsKeysWithStickyCtrlAndPaste() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-notes")
    app.buttons["Terminal"].tap()
    let open = element(app, "terminal-keys")
    XCTAssertTrue(open.waitForExistence(timeout: 5))
    open.tap()
    XCTAssertTrue(element(app, "keys-sheet").waitForExistence(timeout: 5))
    let keys = [
      "escape", "ctrlC", "backspace", "tab", "shiftTab", "enter", "left", "up", "down", "right", "y", "n",
      "1", "2", "3", "4", "5", "6", "7", "8", "9", "ctrl",
    ]
    for key in keys {
      XCTAssertTrue(element(app, "key-\(key)").exists, "missing key \(key)")
    }
    // The system paste button keeps its own accessibility identity.
    let paste = app.buttons["Paste"].firstMatch
    XCTAssertTrue(paste.exists, "missing Paste")
    shot(app, "34-keys-sheet")
    element(app, "key-9").tap()
    XCTAssertTrue(waitForLabel(element(app, "keys-status"), "Sent 9"))
    element(app, "key-backspace").tap()
    XCTAssertTrue(waitForLabel(element(app, "keys-status"), "Sent ⌫"))

    // Sticky Ctrl: one letter, then it lets go.
    element(app, "key-ctrl").tap()
    XCTAssertEqual(element(app, "key-ctrl").value as? String, "On")
    XCTAssertTrue(element(app, "key-ctrlR").waitForExistence(timeout: 5))
    XCTAssertFalse(element(app, "key-1").exists, "while Ctrl is latched the sheet shows letters")
    shot(app, "35-keys-ctrl")
    element(app, "key-ctrlR").tap()
    XCTAssertTrue(waitForLabel(element(app, "keys-status"), "Sent ⌃R"))
    XCTAssertEqual(element(app, "key-ctrl").value as? String, "Off")
    XCTAssertTrue(element(app, "key-1").waitForExistence(timeout: 5))

    // Paste goes through the system paste button: no prompt, no Enter.
    UIPasteboard.general.string = "~/notes.md"
    paste.tap()
    XCTAssertTrue(waitForLabel(element(app, "keys-status"), "Pasted 10 characters"))
  }

  // MARK: TAM-40

  func testFollowTheBottomStopsOnlyWhenTheUserScrollsUp() {
    let app = launch()
    InboxUITestNavigation.openSession(app, "demo-parser")
    let transcript = element(app, "transcript")
    let card = element(app, "live-card")
    XCTAssertTrue(card.waitForExistence(timeout: 10))
    // While the reply wraps, following the bottom moves the header between XCTest locating and tapping it.
    // The finished demo reply holds the collapsed header still. The terminal keeps emitting lines.
    XCTAssertTrue(waitForFinalDemoSentence(element(app, "live-card-reply")))
    app.buttons["live-card-toggle"].tap()
    let lines = element(app, "live-card-lines")
    XCTAssertTrue(lines.waitForExistence(timeout: 5))
    // Expanding grows the card at once; following snaps the bottom back into view after the layout pass.
    XCTAssertTrue(
      waitUntil(timeout: 5) { self.isVisible(card, in: transcript) },
      "opening a session starts at the bottom"
    )
    // While following, the growing live card keeps the bottom in view.
    let initialLines = lines.label
    XCTAssertTrue(waitFor(lines, "label != %@", initialLines, timeout: 5), "the terminal is still updating")
    XCTAssertTrue(isVisible(card, in: transcript))
    XCTAssertFalse(element(app, "chat-to-bottom").exists)

    // The user scrolls up: following stops and the position is kept while the card grows.
    transcript.swipeDown()
    transcript.swipeDown()
    let toBottom = element(app, "chat-to-bottom")
    XCTAssertTrue(toBottom.waitForExistence(timeout: 5), "scrolling up shows ↓ to bottom")
    let first = "Split the config parser into a lexer and a parser, and keep every public API working."
    let anchor = app.staticTexts[first]
    XCTAssertTrue(anchor.waitForExistence(timeout: 5))
    let top = anchor.frame.minY
    shot(app, "36-scrolled-up")
    sleep(3)
    XCTAssertEqual(anchor.frame.minY, top, accuracy: 1, "new screen lines must not move what the user reads")

    app.buttons["Terminal"].tap()
    XCTAssertTrue(element(app, "terminal-caption").waitForExistence(timeout: 5))
    app.buttons["Chat"].tap()
    XCTAssertTrue(anchor.waitForExistence(timeout: 5))
    XCTAssertEqual(anchor.frame.minY, top, accuracy: 1)
    XCTAssertTrue(toBottom.isHittable)

    // ↓ to bottom follows again.
    toBottom.tap()
    XCTAssertTrue(waitFor(toBottom, "exists == false", nil, timeout: 5))
    XCTAssertTrue(waitUntil(timeout: 5) { self.isVisible(card, in: transcript) })
    sleep(3)
    XCTAssertTrue(isVisible(card, in: transcript), "following keeps the growing card in view")
    shot(app, "37-following-again")

    // Sending also follows again.
    transcript.swipeDown()
    XCTAssertTrue(toBottom.waitForExistence(timeout: 5))
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("Also update the docs")
    dismissKeyboardTip(app)
    element(app, "composer-send").tap()
    // Count fresh matches after the layout changes.
    XCTAssertTrue(waitUntil(timeout: 5) {
      app.buttons.matching(identifier: "chat-to-bottom").allElementsBoundByIndex.isEmpty
    }, "sending follows the bottom again")
  }

  func testLargeTextKeepsTabsAndModelReachableAfterScrolling() {
    let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
    checkScrolledInboxAndStatusBar(app)
    InboxUITestNavigation.openSession(app, "demo-parser")
    let menu = element(app, "session-view-menu")
    let picker = element(app, "detail-mode-picker")
    let transcript = element(app, "transcript")
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    let toBottom = element(app, "chat-to-bottom")
    let initialTop = picker.frame.minY
    let start = middleOfTheVisibleChat(app, below: picker)
    // The button scales in once the transcript stops following, so wait for it rather than check at once.
    ElementReadiness.attempt(4, until: toBottom.waitUntilHittable(timeout: 3)) {
      start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 240)))
    }
    XCTAssertTrue(toBottom.waitUntilHittable(timeout: 10), "scrolling up shows the jump-to-bottom button")
    XCTAssertFalse(toBottom.frame.intersects(element(app, "session-composer").frame), "the composer leaves it clear")
    shot(app, "large-text-chat-to-bottom")
    XCTAssertEqual(picker.frame.minY, initialTop, accuracy: 1)
    var edge = app.frame.minX
    for name in ["Chat", "Terminal", "Changes"] {
      let tab = picker.buttons[name]
      XCTAssertTrue(tab.isHittable)
      XCTAssertGreaterThanOrEqual(tab.frame.width, 44)
      XCTAssertGreaterThanOrEqual(tab.frame.height, 44)
      XCTAssertGreaterThanOrEqual(tab.frame.minX, edge)
      XCTAssertTrue(app.frame.contains(tab.frame))
      edge = tab.frame.maxX
    }
    XCTAssertTrue(menu.isHittable)
    // The switch sits under the header, so the title capsule keeps the header row and stays readable (TAM-170).
    XCTAssertGreaterThan(menu.frame.width, app.frame.width / 2, "the title capsule keeps most of the header row")
    XCTAssertTrue(menu.label.contains("Refactor the config parser"))
    XCTAssertEqual(menu.value as? String, "Chat")
    picker.buttons["Terminal"].tap()
    XCTAssertTrue(element(app, "terminal-caption").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "session-pin-button").isHittable)
    let chip = element(app, "session-model-chip")
    XCTAssertTrue(chip.isHittable)
    XCTAssertTrue(chip.label.contains("Codex"))
    XCTAssertLessThanOrEqual(chip.frame.maxX, element(app, "composer-stop").frame.minX)
    shot(app, "large-text-terminal-model")
    chip.tap()
    XCTAssertTrue(element(app, "model-setting").waitForExistence(timeout: 5))
    app.buttons["Done"].tapWhenReady()
    app.buttons["Changes"].tapWhenReady()
    XCTAssertEqual(menu.value as? String, "Changes")
    XCTAssertFalse(chip.exists)
    app.buttons["Chat"].tap()
    XCTAssertTrue(transcript.waitForExistence(timeout: 5))
    XCTAssertTrue(toBottom.waitUntilHittable(timeout: 10), "the transcript kept its scroll position")
  }

  /// At the largest text size the header, the subagents bar and the composer leave a narrow strip of chat, and a swipe
  /// from the transcript's centre lands on the bar. This is where a reader would put the finger.
  private func middleOfTheVisibleChat(_ app: XCUIApplication, below picker: XCUIElement) -> XCUICoordinate {
    let top = max(picker.frame.maxY, element(app, "subagents-toggle").frame.maxY)
    let bottom = element(app, "session-composer").frame.minY
    XCTAssertGreaterThan(bottom - top, 88, "some of the chat stays readable at the largest text size")
    return app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: app.frame.midX, dy: (top + bottom) / 2))
  }

  private func checkScrolledInboxAndStatusBar(_ app: XCUIApplication) {
    let groups = element(app, "inbox-group-menu")
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    XCTAssertTrue(InboxUITestNavigation.reveal(groups, in: app, startingWith: .towardLater))
    XCTAssertEqual(groups.value as? String, "Status")
    XCTAssertTrue(element(app, "inbox-to-top").isHittable)
    shot(app, "large-text-inbox-group-menu")

    // Tap the clock side of the system status bar, outside the app's navigation controls.
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 64, dy: 24)).tap()
    XCTAssertTrue(element(app, "connection-pills").waitUntilHittable(timeout: 5))
    XCTAssertFalse(groups.isHittable)
  }

  // MARK: TAM-41

  /// Waits on state only (TAM-52): the push is routed when the test says so, after it has seen session A, and
  /// every step after a tap waits for the screen it expects instead of checking at once.
  func testPushIntoAnotherSessionThenBackGoesToTheInbox() {
    let app = launch(["-TamokSimulatedPushAfterOpen", Self.reference("demo-cache")])
    InboxUITestNavigation.openSession(app, "demo-auth")
    XCTAssertTrue(element(app, "approval-allow").waitForExistence(timeout: 10), "session A is open")
    XCTAssertTrue(app.navigationBars["Fix login redirect loop"].waitForExistence(timeout: 5))
    shot(app, "38-session-a")
    // Now a push for session B is routed while A is on screen.
    Self.deliverSimulatedPush()
    XCTAssertTrue(app.navigationBars["Pick a cache backend"].waitForExistence(timeout: 10), "the push opened B")
    XCTAssertTrue(element(app, "approval-choice-1").waitForExistence(timeout: 10))
    shot(app, "39-session-b-from-push")
    app.navigationBars["Pick a cache backend"].buttons.element(boundBy: 0).tap()
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: 5), "back goes to the inbox, not to session A")
    XCTAssertTrue(element(app, "session-status").waitForNonExistence(timeout: 10), "B was popped")
    XCTAssertFalse(app.navigationBars["Fix login redirect loop"].exists)
    shot(app, "40-back-in-inbox")
  }
}

extension SessionViewUITests {
  private func waitForFinalDemoSentence(_ reply: XCUIElement) -> Bool {
    // Not an XCTest expectation: after a check that fails it writes a description of the element, which on a hosted CI
    // Mac takes most of the wait while the reply is still streaming.
    waitUntil(timeout: ElementReadiness.timeout) {
      reply.exists && reply.label.hasSuffix("the public API stays as it was.")
    }
  }

  /// Tells the app to route its simulated push now (`SimulatedPushTrigger` in the app, DEBUG only). The test
  /// runner and the app share the Simulator's Darwin notification center.
  static func deliverSimulatedPush() {
    let name = CFNotificationName("com.hardmax.tamok.uitest.deliver-simulated-push" as CFString)
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, nil, nil, true)
  }

  /// `PushReference.forSession`: the first 32 hex characters of SHA-256 over the session id.
  static func reference(_ sessionId: String) -> String {
    String(SHA256.hash(data: Data(sessionId.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32))
  }

  func launch(_ extra: [String] = []) -> XCUIApplication {
    continueAfterFailure = false
    return ReusableDemo.launch(extra)
  }

  /// The element's bottom edge is on screen: following the bottom keeps a growing card's end in view, even when
  /// the card (a streaming reply plus screen lines, TAM-44) is taller than the transcript.
  private func isVisible(_ element: XCUIElement, in container: XCUIElement) -> Bool {
    element.exists && !element.frame.isEmpty && container.frame.contains(CGPoint(
      x: element.frame.midX, y: max(element.frame.minY + 4, element.frame.maxY - 20)
    ))
  }

  private func waitUntil(timeout: TimeInterval, _ condition: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() {
        return true
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    return condition()
  }

  /// iOS shows a one-time "slide to type" keyboard tip on a fresh simulator; it is not part of the app.
  private func dismissKeyboardTip(_ app: XCUIApplication) {
    let tip = app.buttons["Continue"]
    if tip.exists {
      tip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  private func waitFor(_ element: XCUIElement, _ format: String, _ argument: String?, timeout: TimeInterval) -> Bool {
    let predicate = argument.map { NSPredicate(format: format, $0) } ?? NSPredicate(format: format)
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 10) -> Bool {
    waitFor(element, "label == %@", label, timeout: timeout)
  }
}
