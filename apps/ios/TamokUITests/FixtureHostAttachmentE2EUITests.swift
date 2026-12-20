import XCTest

/// E2E for attachments and previews (TAM-25) against a real `tamok-host serve --fixtures`: "Refactor auth
/// middleware" (fixture:auth) names an image the agent made and a notes file in the host's throwaway repository,
/// and both preview through the host's policy. Attaching a photo uploads it to the host's data directory; the
/// fake agent then receives the message with the stored path, and the file is on the host. Skipped without
/// `scripts/e2e`.
@MainActor
final class FixtureHostAttachmentE2EUITests: TimedUITestCase {
  private var host = FixtureHost.unset

  override func setUp() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else {
      throw XCTSkip("Run through scripts/e2e: TAMOK_E2E_HOST and TAMOK_E2E_CODE are not set")
    }
    self.host = host
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
  }

  func testTheAgentsImageAndNotesPreviewFromTheHost() {
    let app = launchPaired()
    open(app, "fixture:auth")
    let thumbnail = element(app, "file-thumbnail-login.png")
    XCTAssertTrue(thumbnail.waitForExistence(timeout: 10))
    let loaded = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", "Loaded"), object: thumbnail
    )
    XCTAssertEqual(XCTWaiter().wait(for: [loaded], timeout: 10), .completed, "the host sent a thumbnail")
    shot(app, "e2e-20-agent-image")
    thumbnail.tap()
    XCTAssertTrue(element(app, "file-preview-image").waitForExistence(timeout: 10), "the host served the image")
    shot(app, "e2e-21-image-preview")
    element(app, "file-preview-done").tap()
    element(app, "file-chip-NOTES.md").tap()
    let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "shop_session")).firstMatch
    XCTAssertTrue(line.waitForExistence(timeout: 10), "the host served the notes")
    shot(app, "e2e-22-notes-preview")
  }

  func testAnAttachedPhotoReachesTheHostAndItsPathTheAgent() async throws {
    let app = launchPaired()
    open(app, "fixture:docs")
    element(app, "composer-attach").tap()
    let sample = app.buttons["Sample Image"].firstMatch
    XCTAssertTrue(sample.waitForExistence(timeout: 5))
    sample.tap()
    XCTAssertTrue(element(app, "attachment-chip-0").waitForExistence(timeout: 5))
    let field = element(app, "composer-field")
    field.tap()
    field.typeText("What is on this photo?")
    shot(app, "e2e-23-attachment-composer")
    element(app, "composer-send").tap()
    XCTAssertTrue(element(app, "delivery-delivered").waitForExistence(timeout: 15))
    let sent = app.buttons.matching(NSPredicate(
      format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
      "file-thumbnail-",
      "-sample-photo.jpg"
    )).firstMatch
    XCTAssertTrue(sent.waitForExistence(timeout: 10), "the uploaded photo shows in the sent bubble")
    XCTAssertTrue(app.staticTexts["What is on this photo?"].exists)
    shot(app, "e2e-24-attachment-sent")

    let state = try await host.state()
    let write = try XCTUnwrap(state.writes.last { $0.sessionId == "fixture:docs" && $0.kind == "text" })
    let text = try XCTUnwrap(write.text)
    XCTAssertTrue(text.hasPrefix("What is on this photo?\n"), text)
    let path = String(text.dropFirst("What is on this photo?\n".count))
      .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    XCTAssertTrue(path.hasSuffix("-sample-photo.jpg"), path)
    // The host may list /tmp as /private/tmp: match the stored name, which is unique.
    let name = (path as NSString).lastPathComponent
    let stored = try XCTUnwrap(state.attachments?.first { $0.path.hasSuffix("/" + name) }, "the file is on the host")
    XCTAssertGreaterThan(stored.byteCount, 1000)
    let audit = try XCTUnwrap(state.audit.first { $0.kind == "uploadAttachment" })
    XCTAssertEqual(audit.result, "ok")
    XCTAssertEqual(audit.byteCount, stored.byteCount)
    XCTAssertEqual(audit.detail, "\(name), \(stored.byteCount) bytes")
  }

  // MARK: - Helpers

  private func launchPaired() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "NO", "-TamokSampleAttachment", "YES"] + InboxLaunch.reset + [
      "-TamokPushExplanationDismissed", "YES",
      "-TamokE2EHost", host.baseURL.absoluteString,
      "-TamokE2EPairingCode", host.code,
    ]
    app.launch()
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: 20), "the app did not pair with the fixture host")
    return app
  }

  private func open(_ app: XCUIApplication, _ sessionId: String) {
    let row = element(app, "session-\(sessionId)")
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    for _ in 0 ..< 4 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    row.tap()
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 10))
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
