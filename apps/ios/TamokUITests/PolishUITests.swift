import XCTest

/// TAM-58 regressions, using only the in-app demo host.
@MainActor
final class PolishUITests: TimedUITestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  func testDraggingTheTranscriptDismissesTheKeyboard() {
    let app = launch()
    openChat(app)
    focusComposer(app)
    let transcript = app.scrollViews["transcript"]
    let reply = transcript.descendants(matching: .any)["live-card-reply"].firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    XCTAssertTrue(reply.isHittable)
    let keyboard = app.keyboards.firstMatch
    let composer = element(app, "composer-field")

    // The scroll frame extends behind the chrome. Anchor the drag in visible reply text.
    let message = reply.frame.intersection(transcript.frame)
    XCTAssertFalse(message.isEmpty)
    let top = max(message.minY, app.navigationBars.firstMatch.frame.maxY)
    let bottom = min(message.maxY, composer.frame.minY, keyboard.frame.minY)
    XCTAssertGreaterThan(bottom, top)
    let start = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: message.midX, dy: (top + bottom) / 2))
    start.press(forDuration: 0.1, thenDragTo: keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))

    assertKeyboardDismissed(app)
    XCTAssertEqual(element(app, "session-view-menu").value as? String, "Chat")
    XCTAssertTrue(transcript.exists)
    shot(app, "polish-keyboard-drag-light")
  }

  func testOutsideTapPreservesTheDraftAndFollowBottom() {
    let app = launch(appearance: "dark")
    openChat(app)
    focusComposer(app)
    XCTAssertFalse(element(app, "chat-to-bottom").exists, "opening the keyboard is a layout change")
    let field = element(app, "composer-field")
    let draft = "Keep this draft on the phone"
    field.typeText(draft)
    let keyboard = app.keyboards.firstMatch
    XCTAssertLessThanOrEqual(element(app, "composer-send").frame.maxY, keyboard.frame.minY)
    XCTAssertLessThanOrEqual(element(app, "composer-stop").frame.maxY, keyboard.frame.minY)
    shot(app, "polish-composer-editing-dark")
    tapTranscriptMargin(app)
    assertKeyboardDismissed(app)
    XCTAssertEqual(field.value as? String, draft)
    XCTAssertFalse(element(app, "delivery-sending").exists)
    XCTAssertFalse(element(app, "delivery-delivered").exists)
    XCTAssertFalse(element(app, "chat-to-bottom").exists, "closing the keyboard keeps following")
    shot(app, "polish-composer-dismissed-dark")
  }

  func testChatComposerWrapsAndScrollsWhileEditing() {
    checkMultilineComposer(terminal: false)
  }

  func testTerminalComposerWrapsAndScrollsWhileEditing() {
    checkMultilineComposer(terminal: true)
  }

  func testLongSoftWrappedMessageWithoutNewlinesDoesNotCrashAndStacksCleanly() {
    let app = launch()
    openChat(app)
    focusComposer(app)
    let field = element(app, "composer-field")
    let part1 = "Review this long message without any newline first so the composer crosses from one line "
    let part2 = "to two wrapped lines cleanly and expands to full stacked width across the screen. "
    let part3 = "Keep typing multiple English sentences with punctuation, numbers (12345), and steady wording so the "
      + "text field grows past six visible lines and begins internal scrolling while keeping keyboard focus, "
      + "avoiding layout oscillation, and never dropping a single character while editing on iPhone."
    // Use `app.typeText` once focused so XCTest does not re-tap the center of the multiline text view.
    app.typeText(part1)
    app.typeText(part2)
    app.typeText(part3)
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.exists, "keyboard stays focused while typing a long soft-wrapped message")
    let send = element(app, "composer-send")
    XCTAssertTrue(send.waitUntilSettled())
    XCTAssertGreaterThanOrEqual(
      field.frame.width,
      app.frame.width * 0.7,
      "soft-wrapped message expands to full stacked width (\(field.frame.width) vs \(app.frame.width))"
    )
    XCTAssertTrue(send.isEnabled)
    XCTAssertGreaterThanOrEqual(send.frame.minY, field.frame.maxY - 1)
    XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY)

    app.typeText("\n\nSecond paragraph after explicit newlines: remove trailing")
    app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9))
    XCTAssertTrue(keyboard.exists)
    let draftBeforeSwitch = field.value as? String ?? ""
    XCTAssertGreaterThanOrEqual(draftBeforeSwitch.count, 450, "long draft retained: \(draftBeforeSwitch.count) chars")
    XCTAssertTrue(draftBeforeSwitch.contains("\n\n"))
    XCTAssertTrue(draftBeforeSwitch.hasSuffix("remove"), "deleted trailing word: \(draftBeforeSwitch.suffix(30))")

    let dismissButton = element(app, "composer-keyboard-done")
    XCTAssertTrue(dismissButton.exists)
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: dismissButton.frame.midX, dy: dismissButton.frame.midY))
      .tap()
    assertKeyboardDismissed(app)

    app.buttons["Terminal"].tap()
    XCTAssertTrue(element(app, "terminal-caption").waitForExistence(timeout: 5))
    app.buttons["Chat"].tap()
    XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, draftBeforeSwitch)
    XCTAssertFalse(element(app, "delivery-sending").exists)
    XCTAssertFalse(element(app, "delivery-delivered").exists)
  }

  func testSwitchingToTerminalKeepsTheFocusedDraft() {
    let app = launch()
    openChat(app)
    focusComposer(app)
    let field = element(app, "composer-field")
    field.typeText("Draft")
    app.buttons["Terminal"].tap()
    XCTAssertTrue(element(app, "terminal-caption").waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    app.typeText(" in terminal")
    XCTAssertEqual(field.value as? String, "Draft in terminal")
    app.buttons["Changes"].tap()
    assertKeyboardDismissed(app)
    app.buttons["Chat"].tap()
    XCTAssertEqual(field.value as? String, "Draft in terminal")
    XCTAssertFalse(element(app, "delivery-sending").exists)
  }

  func testTappingTheTranscriptDismissesTheKeyboard() {
    let app = launch()
    openChat(app)
    focusComposer(app)
    element(app, "live-card-reply").tap()
    assertKeyboardDismissed(app)
  }

  func testSettingsCanPreviewAndCloseOnboarding() {
    let app = launch()
    element(app, "settings-button").tap()
    XCTAssertTrue(element(app, "settings-done").waitForExistence(timeout: 5))
    let macBook = element(app, "settings-host-demo-mbp")
    XCTAssertTrue(macBook.waitForExistence(timeout: 5))
    let form = app.collectionViews.firstMatch
    let show = element(app, "settings-show-onboarding")
    reveal(show) { form.swipeUp(velocity: .slow) }
    show.tap()
    XCTAssertTrue(element(app, "onboarding-welcome").waitForExistence(timeout: 5))
    shot(app, "polish-onboarding-welcome-light")
    element(app, "onboarding-demo-close").tap()
    XCTAssertTrue(element(app, "settings-done").waitForExistence(timeout: 5))
    // Another downward swipe at the top would dismiss Settings.
    reveal(macBook) { form.swipeDown(velocity: .slow) }
    XCTAssertTrue(element(app, "settings-host-demo-mini").exists)
    let demoMode = app.switches["settings-demo-toggle"]
    // The sheet itself is still springing back from the last downward swipe.
    XCTAssertTrue(demoMode.waitUntilHittable())
    XCTAssertEqual(demoMode.value as? String, "1")
    element(app, "settings-done").tap()
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 5))
  }

  func testInboxPreviewAndActivityArePlainText() {
    let app = launch()
    let row = element(app, "session-demo-auth")
    XCTAssertTrue(row.label.contains("Claude wants to run: npm test -- --watch=false"))
    XCTAssertFalse(row.label.contains("**"))
    XCTAssertFalse(row.label.contains("https://"))
    XCTAssertFalse(row.label.contains("`"))
    shot(app, "polish-inbox-light")
    let parser = element(app, "session-demo-parser")
    ElementReadiness.attempt(6, until: parser.isHittable) {
      element(app, "inbox").swipeUp()
    }
    XCTAssertEqual(element(app, "activity-demo-parser").label, "$ swift test --filter ConfigParserTests")
  }

  private func launch(appearance: String = "light", extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES", "-TamokAppearance", appearance] + InboxLaunch.reset + extra
    app.launch()
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    return app
  }

  private func openChat(_ app: XCUIApplication) {
    let row = element(app, "session-demo-parser")
    ElementReadiness.attempt(6, until: row.isHittable) {
      element(app, "inbox").swipeUp()
    }
    row.tap()
    XCTAssertTrue(element(app, "composer-field").waitForExistence(timeout: 10))
  }

  private func tapTranscriptMargin(_ app: XCUIApplication) {
    // The left inset just above the floating composer (TAM-161) is outside every message, preview and live-card
    // control; the transcript itself runs on under the composer.
    let field = settledOpenComposerField(app)
    let transcript = element(app, "transcript").frame
    // Never on the keyboard: a tap there types a letter into the draft.
    let bottom = min(transcript.maxY, field.minY - 16, app.keyboards.firstMatch.frame.minY - 16)
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: transcript.minX + 8, dy: bottom - 12)).tap()
  }

  /// Taps the terminal caption, or the transcript margin, and waits for the keyboard to go. The caption must end
  /// above the floating composer, or the tap lands on the composer.
  private func dismissKeyboardOutsideTheComposer(_ app: XCUIApplication, terminal: Bool) {
    if terminal {
      let caption = element(app, "terminal-caption")
      let field = settledOpenComposerField(app)
      XCTAssertLessThanOrEqual(caption.frame.maxY, field.minY + 1, "the caption ends above the composer")
      caption.tap()
    } else {
      tapTranscriptMargin(app)
    }
    assertKeyboardDismissed(app)
  }

  /// The field's frame once the composer has opened above the keyboard (see `focusComposer`). The composer's own
  /// accessibility frame can keep an old position, so measure from the field.
  private func settledOpenComposerField(_ app: XCUIApplication) -> CGRect {
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard is up")
    let attach = element(app, "composer-attach")
    XCTAssertTrue(ElementReadiness.wait { isBelowField(attach, app) }, "the composer is open")
    let field = element(app, "composer-field")
    XCTAssertTrue(field.waitUntilSettled(), "the composer is in place")
    let keyboardTop = app.keyboards.firstMatch.frame.minY
    XCTAssertTrue(ElementReadiness.wait { field.frame.maxY <= keyboardTop }, "the composer sits above the keyboard")
    return field.frame
  }

  private func focusComposer(_ app: XCUIApplication) {
    element(app, "composer-field").tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    let tip = app.buttons["Continue"]
    if tip.exists {
      tip.tap()
    }
    // The keyboard can be up before the composer has begun to open, and until then every frame in it holds still. Its
    // own accessibility frame can keep the old height after it has opened, so look at a control instead.
    let attach = element(app, "composer-attach")
    XCTAssertTrue(ElementReadiness.wait { isBelowField(attach, app) }, "the composer opens a row below the field")
    XCTAssertTrue(attach.waitUntilHittable())
  }

  /// The open composer's controls share a row below the field; in the compact one they stand beside it.
  private func isBelowField(_ control: XCUIElement, _ app: XCUIApplication) -> Bool {
    control.frame.minY >= element(app, "composer-field").frame.maxY - 1
  }

  private func assertKeyboardDismissed(_ app: XCUIApplication) {
    let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 0"), object: app.keyboards)
    XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed)
    XCTAssertEqual(app.keyboards.count, 0)
  }

  /// Swipes until `target` is hittable. Asks for hittability only once the row has settled on screen: a `hittable`
  /// query on a row the form has not laid out records "Activation point invalid" and fails the test.
  private func reveal(_ target: XCUIElement, swipe: () -> Void) {
    let reached = ElementReadiness.attempt(8, until: target.waitUntilHittable(timeout: 2), swipe)
    XCTAssertTrue(reached, "Expected to reach the Settings row")
  }

  private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

extension PolishUITests {
  /// While writing, the field has the full width and attach, model, Stop and Send share the row below it.
  private func assertInputRow(_ app: XCUIApplication, around field: XCUIElement) {
    let send = element(app, "composer-send")
    XCTAssertTrue(send.waitUntilSettled())
    // Not against the composer's own frame: its accessibility frame can keep its compact height for the whole
    // test while the field and every control report where they are drawn. The row below the field is checked below.
    XCTAssertGreaterThanOrEqual(field.frame.width, app.frame.width * 0.8, "the field has the full width")
    XCTAssertFalse(app.buttons["composer-dictate"].exists)
    var previousEdge = app.frame.minX
    for id in ["composer-attach", "session-model-chip", "composer-stop", "composer-keyboard-done", "composer-send"] {
      let control = element(app, id)
      XCTAssertTrue(control.waitUntilHittable(), id)
      XCTAssertTrue(app.frame.contains(control.frame), id)
      XCTAssertGreaterThanOrEqual(control.frame.minX, previousEdge - 1, id)
      // Frames can come back a hair under 44 (43.99999999999994) when the row sits at a fractional offset.
      XCTAssertGreaterThanOrEqual(control.frame.width, 44 - 0.01, id)
      XCTAssertGreaterThanOrEqual(control.frame.height, 44 - 0.01, id)
      XCTAssertGreaterThanOrEqual(control.frame.minY, field.frame.maxY - 1, "\(id) is below the field")
      previousEdge = control.frame.maxX
    }
  }

  /// Tapping the field opens the composer once. After that nothing but the field's height changes: not on the first
  /// letter, not when the text wraps, and not when the draft is as tall as it gets.
  func testNothingMovesWhileTyping() {
    let app = launch()
    openChat(app)
    let field = element(app, "composer-field")
    XCTAssertFalse(isBelowField(element(app, "composer-attach"), app), "one row until the field has the focus")
    focusComposer(app)
    XCTAssertTrue(element(app, "composer-keyboard-done").waitUntilSettled())
    let ids = ["composer-attach", "session-model-chip", "composer-stop", "composer-keyboard-done"]
    func frames() -> [CGRect] {
      ids.map { element(app, $0).frame }
    }
    let row = frames()
    let column = field.frame
    shot(app, "composer-focused-empty")
    var primary: CGRect?
    for text in ["R", "un the tests ", "and tell me which of them fail on a clean checkout ", "\n2\n3\n4\n5\n6\n7"] {
      field.typeText(text)
      let send = element(app, "composer-send")
      XCTAssertTrue(send.waitUntilSettled())
      for (id, pair) in zip(ids, zip(row, frames())) {
        assertSame(pair.0, pair.1, "\(id) after “\(text)”")
      }
      assertSame(primary ?? send.frame, send.frame, "Send after “\(text)”")
      primary = send.frame
      XCTAssertEqual(field.frame.minX, column.minX, accuracy: 0.5)
      XCTAssertEqual(field.frame.width, column.width, accuracy: 0.5)
      XCTAssertEqual(field.frame.maxY, column.maxY, accuracy: 0.5, "the text grows upwards")
    }
    shot(app, "composer-long-draft")
  }

  /// Moves the caret to the start of the draft with the arrow keys, as a hardware keyboard does: up past the first
  /// line, then ⌘← to its start (⌘↑ does not reach this field). The text view scrolls that line into view. Dragging
  /// to the top and tapping line 1 depended on how far each drag got, and on a hosted CI Mac the drags fell short.
  private func moveCaretToTheStart(of field: XCUIElement) {
    for _ in 0 ..< 20 {
      field.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
    }
    field.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: .command)
  }

  private func assertSame(_ old: CGRect, _ new: CGRect, _ message: String) {
    let moved = max(
      abs(old.minX - new.minX), abs(old.minY - new.minY), abs(old.width - new.width), abs(old.height - new.height)
    )
    XCTAssertLessThanOrEqual(moved, 0.5, "\(message): \(old) → \(new)")
  }

  private func checkMultilineComposer(terminal: Bool) {
    // A still demo agent in both: while the agent streams, the draft can scroll back to its caret between the drags and
    // the tap on the first line (seen on a hosted CI Mac), so the tap lands on a later line.
    let app = launch(extra: ["-TamokStaticDemoScreen"])
    openChat(app)
    if terminal {
      app.buttons["Terminal"].tap()
    }
    focusComposer(app)
    let field = element(app, "composer-field")
    field.typeText("A")
    assertInputRow(app, around: field)
    let single = field.frame.height
    field.typeText("\n")
    let step = field.frame.height - single
    XCTAssertGreaterThan(step, 8, "an explicit return reserves room for the caret")
    let wrapped = String(repeating: "width ", count: 16) + "end"
    field.typeText(wrapped)
    XCTAssertGreaterThan(field.frame.height, single + step + 5, "soft wraps grow the editor with the keyboard open")
    field.typeText("\nC\nD\nE\nF")
    let capped = field.frame.height
    XCTAssertEqual(capped, single + 5 * step, accuracy: 5, "growth stops at six visible lines")
    field.typeText("\nG\nH\nI\nJ")
    XCTAssertEqual(field.frame.height, capped, accuracy: 2)
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    // Tap the end of the last visible line to prove the caret's line has scrolled into view.
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.91)).tap()
    field.typeText("!")
    let draft = "A\n" + wrapped + "\nC\nD\nE\nF\nG\nH\nI\nJ!"
    XCTAssertEqual(field.value as? String, draft)
    moveCaretToTheStart(of: field)
    app.typeText("1")
    let edited = field.value as? String ?? ""
    XCTAssertTrue(edited.components(separatedBy: "\n").first?.contains("1") == true, "Edited draft: \(edited)")
    XCTAssertEqual(edited.replacingOccurrences(of: "1", with: ""), draft)
    dismissKeyboardOutsideTheComposer(app, terminal: terminal)
    app.buttons[terminal ? "Chat" : "Terminal"].tap()
    XCTAssertEqual(field.value as? String, edited)
    XCTAssertTrue(element(app, "composer-send").isEnabled)
    if !terminal {
      app.buttons["Chat"].tap()
    }
    XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 5))
    XCTAssertFalse(element(app, "delivery-sending").exists)
    XCTAssertFalse(element(app, "delivery-delivered").exists)
  }
}
