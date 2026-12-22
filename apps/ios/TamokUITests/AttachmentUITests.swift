import XCTest

/// Attachments and file previews against the in-app demo host (TAM-25). "Write release notes" (demo-notes) names
/// an image the agent made (docs/release/hero.png) and a file it wrote (docs/RELEASE-0.4.md). The photo picker runs
/// out of process, so the composer test attaches the debug sample image (`-TamokSampleAttachment`).
@MainActor
final class AttachmentUITests: TimedUITestCase {
  /// "Save in the repository": the chip shows the exact path before Send, and the sent message names the file in the
  /// session's folder instead of the host's own folder.
  func testDraftAndPhotoSurviveBackNavigationAndRelaunch() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let text = "Keep this original draft"
    app.launchArguments = [
      "-TamokDemo",
      "YES",
      "-TamokSampleAttachment",
      "YES",
      "-TamokDraftTestNamespace",
      UUID().uuidString,
    ] + InboxLaunch.reset
    app.launch()
    openSession(app, "demo-notes")
    let field = element(app, "composer-field")
    field.tap()
    field.typeText(text)
    element(app, "composer-attach").tap()
    let sample = app.buttons["Sample Image"].firstMatch
    // The menu is still opening when its items exist, and a tap then is lost.
    sample.tapWhenReady()
    let chip = element(app, "attachment-chip-0")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    openSession(app, "demo-notes")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, text)

    app.terminate()
    app.launch()
    openSession(app, "demo-notes")
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, text)
    element(app, "composer-send").tap()
    XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 15))
    XCTAssertTrue(chip.waitForNonExistence(timeout: ElementReadiness.timeout))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    openSession(app, "demo-notes")
    XCTAssertFalse(chip.exists)
    XCTAssertNotEqual(field.value as? String, text)
  }

  func testSaveInTheRepositoryShowsThePathAndSendsTheRepositoryPath() {
    let app = launch()
    openSession(app, "demo-notes")
    element(app, "composer-attach").tap()
    let sample = app.buttons["Sample Image"].firstMatch
    // The menu is still opening when its items exist, and a tap then is lost.
    sample.tapWhenReady()
    let toggle = element(app, "attachment-repository-0")
    XCTAssertTrue(toggle.waitForExistence(timeout: 5), "a session with a folder offers the repository")
    XCTAssertEqual(toggle.value as? String, "Off")
    toggle.tap()
    XCTAssertEqual(toggle.value as? String, "On, attachments/sample-photo.jpg")
    XCTAssertEqual(
      element(app, "attachment-preview-0").value as? String,
      "attachments/sample-photo.jpg",
      "the path shows before Send"
    )
    XCTAssertEqual(
      element(app, "attachment-destination-0").label,
      "Saves sample-photo.jpg to /Users/demo/dev/docs/attachments/sample-photo.jpg",
      "the full destination shows before Send"
    )
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("Implement this design")
    element(app, "composer-send").tap()
    // Unlike the host's own copy, the repository path stays in the message the user sent.
    let sent = app.staticTexts.matching(NSPredicate(
      format: "label BEGINSWITH %@ AND label CONTAINS %@", "Implement this design",
      "/Users/demo/dev/docs/attachments/sample-photo.jpg"
    )).firstMatch
    XCTAssertTrue(sent.waitForExistence(timeout: 10), "the message names the file in the session's folder")
    // The message names docs/attachments/sample-photo.jpg, not the host's stamped copy.
    let saved = element(app, "file-thumbnail-sample-photo.jpg")
    XCTAssertTrue(saved.waitForExistence(timeout: 10), "the message names the file in the session's folder")
    XCTAssertFalse(element(app, "file-thumbnail-20261128-101500-sample-photo.jpg").exists)
    shot(app, "64-sent-to-repository-light")
  }

  /// A `+` menu row that lies on top of the glass composer still works (TAM-161). With a two-line draft and the
  /// keyboard down, "Choose template", the row nearest the `+`, sits over the capsule.
  func testChooseTemplateFromThePlusMenuOverATwoLineDraft() {
    let app = launch()
    openSession(app, "demo-notes")
    let field = element(app, "composer-field")
    field.tap()
    let draft = "Keep this\nsecond line"
    field.typeText(draft)
    let transcript = element(app, "transcript").frame
    let composer = element(app, "session-composer")
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: transcript.minX + 8, dy: composer.frame.minY - 12)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    // XCTest reports the `+` menu button as not hittable even when a tap on it works, so the test taps it directly.
    element(app, "composer-attach").tap()
    let choose = element(app, "composer-templates")
    XCTAssertTrue(choose.waitUntilSettled(timeout: 10))
    shot(app, "65-plus-menu-over-composer")
    choose.tapWhenReady()
    let cancel = element(app, "templates-cancel")
    XCTAssertTrue(cancel.waitForExistence(timeout: 5), "Choose template opens the templates")
    cancel.tapWhenReady()
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, draft)
  }

  func testChatPreviewsTogglePersistsAndChipsOpenOnTap() {
    let app = launch()
    XCTAssertTrue(element(app, "settings-button").waitForExistence(timeout: 10))
    element(app, "settings-button").tap()
    let toggle = app.switches["settings-chat-previews"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 8))
    XCTAssertEqual(toggle.value as? String, "1", "chat previews default to on")
    tapPreviewSwitch(toggle)
    element(app, "settings-done").tap()
    app.terminate()
    app.launch()
    openSession(app, "demo-notes")
    let chip = element(app, "file-chip-hero.png")
    XCTAssertTrue(chip.waitForExistence(timeout: 8))
    XCTAssertFalse(element(app, "file-thumbnail-hero.png").exists)
    XCTAssertFalse((chip.value as? String ?? "").isEmpty)
    XCTAssertTrue(element(app, "file-chip-proof.pdf").exists)
    shot(app, "64-chat-previews-off-light")
    chip.tap()
    XCTAssertTrue(element(app, "file-preview-image").waitForExistence(timeout: 8))
    element(app, "file-preview-done").tapWhenReady()
    app.navigationBars.buttons.element(boundBy: 0).tapWhenReady()
    element(app, "settings-button").tapWhenReady()
    XCTAssertTrue(toggle.waitForExistence(timeout: 8))
    XCTAssertEqual(toggle.value as? String, "0", "the off setting survives relaunch")
    tapPreviewSwitch(toggle)
    element(app, "settings-done").tap()
    openSession(app, "demo-notes")
    XCTAssertTrue(element(app, "file-thumbnail-hero.png").waitForExistence(timeout: 8))
  }

  /// Flips the switch once Settings has finished presenting: a tap during the presentation is lost.
  private func tapPreviewSwitch(_ toggle: XCUIElement) {
    let before = toggle.value as? String ?? ""
    XCTAssertTrue(toggle.waitUntilHittable(), "the chat previews switch is ready")
    // The accessibility element spans the form row. Tap the switch at its trailing edge.
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    XCTAssertTrue(toggle.waitUntil("value != %@", before), "the switch flips")
  }

  // MARK: - Flows

  func testImagesAndFilesInTheChatOpenAsPreviews() {
    let app = launch()
    openSession(app, "demo-notes")
    let thumbnail = element(app, "file-thumbnail-hero.png")
    XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), "the image the agent made shows inline")
    let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Loaded"), object: thumbnail)
    XCTAssertEqual(XCTWaiter().wait(for: [loaded], timeout: 10), .completed)
    XCTAssertTrue(element(app, "file-chip-RELEASE-0.4.md").exists, "the file the agent wrote is a chip")

    thumbnail.tap()
    XCTAssertTrue(element(app, "file-preview-image").waitForExistence(timeout: 10), "tap shows the image")
    element(app, "file-preview-done").tapWhenReady()

    element(app, "file-chip-RELEASE-0.4.md").tapWhenReady()
    XCTAssertTrue(element(app, "file-preview-text").waitForExistence(timeout: 10), "tap shows the Markdown")
    let heading = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Attachments:")).firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    element(app, "file-preview-done").tap()
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("Review the proof")
    if app.buttons["Continue"].exists {
      app.buttons["Continue"].tap()
    }
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    element(app, "file-chip-proof.pdf").tap()
    XCTAssertTrue(element(app, "file-preview-pdf").waitForExistence(timeout: 10))
    element(app, "file-preview-done").tapWhenReady()
    XCTAssertEqual(field.value as? String, "Review the proof")
    XCTAssertTrue(thumbnail.waitForExistence(timeout: 5))
  }

  func testAttachAPhotoThenSendAddsItsPathToTheMessage() {
    let app = launch()
    openSession(app, "demo-notes")
    element(app, "composer-attach").tap()
    let sample = app.buttons["Sample Image"].firstMatch
    // The menu is still opening when its items exist, and a tap then is lost.
    sample.tapWhenReady()
    XCTAssertTrue(element(app, "attachment-chip-0").waitForExistence(timeout: 5), "the photo waits as a chip")
    // What Send does with the photo is one tap away instead of always on screen (TAM-155).
    let info = element(app, "composer-attachment-info")
    XCTAssertTrue(info.exists)
    XCTAssertTrue(info.label.contains("Send uploads the file to the Mac"))
    XCTAssertTrue(element(app, "composer-send").isEnabled, "a photo alone can be sent")
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("What is on this photo?")

    element(app, "composer-send").tap()
    XCTAssertTrue(app.staticTexts["What is on this photo?"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "/Tamok/attachments/"))
      .firstMatch.exists)
    XCTAssertFalse(element(app, "attachment-chip-0").exists, "chips clear after sending")
    let own = element(app, "file-thumbnail-20261128-101500-sample-photo.jpg")
    XCTAssertTrue(own.waitForExistence(timeout: 10), "the sent photo shows in the user's message")
    let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Loaded"), object: own)
    XCTAssertEqual(XCTWaiter().wait(for: [loaded], timeout: 10), .completed)
  }

  // MARK: - Helpers

  private func launch() -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    let arguments = ["-TamokDemo", "YES", "-TamokSampleAttachment", "YES"]
      + InboxLaunch.reset
    // Start each test at the device default. A relaunch in the same test must keep its edits.
    app.launchArguments = arguments + ["-TamokResetChatPreviews"]
    app.launch()
    app.launchArguments = arguments
    return app
  }

  private func openSession(_ app: XCUIApplication, _ id: String) {
    InboxUITestNavigation.openSession(app, id)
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

extension AttachmentUITests {
  /// Tapping a chip previews the file and tapping its ✕ removes it. Closing the preview gives back the composer as it
  /// was: the draft, the files and the keyboard.
  func testPreviewingAnAttachmentKeepsTheDraftTheFilesAndTheKeyboard() {
    let app = launch()
    openSession(app, "demo-notes")
    for _ in 0 ..< 2 {
      element(app, "composer-attach").tap()
      let sample = app.buttons["Sample Image"].firstMatch
      // The menu is still opening when its items exist, and a tap then is lost.
      sample.tapWhenReady()
      XCTAssertTrue(sample.waitForNonExistence(timeout: 5))
    }
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("What is this?")
    if app.buttons["Continue"].exists {
      app.buttons["Continue"].tap()
    }
    let first = element(app, "attachment-preview-0")
    XCTAssertEqual(first.label, "Preview sample-photo.jpg")
    first.tap()
    XCTAssertTrue(element(app, "file-preview-image").waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["1 of 2"].exists)
    shot(app, "66-attachment-preview")
    app.swipeLeft()
    XCTAssertTrue(app.staticTexts["2 of 2"].waitForExistence(timeout: 5), "a swipe shows the next file")
    element(app, "attachment-preview-done").tap()
    XCTAssertTrue(element(app, "attachment-preview-done").waitForNonExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "What is this?")
    XCTAssertTrue(element(app, "attachment-chip-1").exists, "both files are still attached")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard is back")

    let remove = element(app, "attachment-remove-0")
    XCTAssertEqual(remove.label, "Remove sample-photo.jpg")
    XCTAssertGreaterThanOrEqual(remove.frame.width, 44 - 0.01)
    XCTAssertGreaterThanOrEqual(remove.frame.height, 44 - 0.01)
    XCTAssertLessThanOrEqual(first.frame.maxX, remove.frame.minX + 0.01, "the two do not overlap")
    remove.tap()
    XCTAssertTrue(element(app, "attachment-chip-1").waitForNonExistence(timeout: 5))
    XCTAssertFalse(element(app, "attachment-preview-done").exists, "removing a file does not open it")
  }
}
