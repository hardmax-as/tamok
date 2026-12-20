import XCTest

/// Inline diff review comments against the in-app demo host (TAM-247). "Fix login redirect loop" (demo-auth) has a
/// dirty worktree and waits on an approval, so it cannot take text until the approval is answered.
@MainActor
final class DiffCommentUITests: TimedUITestCase {
  static let redirect = "src/auth/redirect.ts"
  static let addedLine = "Never send a signed-in user back"

  func testACommentWaitsOnThePhoneUntilAddToReplyPutsItInTheDraft() {
    let app = launch()
    openChanges(app)
    // Answer the waiting approval so the session takes text again.
    element(app, "approval-banner-review").tap()
    XCTAssertTrue(element(app, "approval-review-allow").waitForExistence(timeout: 5))
    element(app, "approval-review-allow").tap()
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Working"))

    commentOnTheAddedLine(app, "Keep the original target")
    XCTAssertEqual(element(app, "diff-review-count").label, "1 comment")
    let add = element(app, "diff-review-add")
    XCTAssertTrue(add.isEnabled)
    XCTAssertFalse(element(app, "diff-review-copy").exists, "Copy lives in the review sheet when Add is available")
    shot(app, "diff-comment-bar")

    add.tap()
    let field = element(app, "composer-field")
    XCTAssertTrue(field.waitForExistence(timeout: 10), "Add to Reply opens Chat")
    let draft = field.value as? String ?? ""
    XCTAssertTrue(draft.contains("`\(Self.redirect):"), "the note names path:line: \(draft)")
    XCTAssertTrue(draft.contains("Keep the original target"))
    XCTAssertTrue(draft.contains("> + "), "the note quotes the added line")
    XCTAssertFalse(element(app, "diff-view").exists)
    shot(app, "diff-comment-in-draft")
  }

  func testAReadOnlySessionOffersCopyAndAnEditableCard() {
    let app = launch()
    openChanges(app)
    commentOnTheAddedLine(app, "First note")
    XCTAssertTrue(element(app, "diff-review-copy").exists, "the approval is pending: copy instead of adding")
    XCTAssertFalse(element(app, "diff-review-add").isEnabled)

    // Tap the card to edit it, then delete it from the sheet.
    card(app).tap()
    let field = element(app, "diff-comment-field")
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "First note")
    element(app, "diff-comment-delete").tap()
    XCTAssertTrue(waitForAbsence(card(app)), "deleted: the card goes")
    XCTAssertFalse(element(app, "diff-review-bar").exists, "and so does the bar")
  }

  // MARK: - Helpers

  private func commentOnTheAddedLine(_ app: XCUIApplication, _ text: String) {
    element(app, "changes-file-\(Self.redirect)").tap()
    XCTAssertTrue(element(app, "diff-view").waitForExistence(timeout: 10))
    let line = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", Self.addedLine)).firstMatch
    XCTAssertTrue(line.waitForExistence(timeout: 10))
    line.tap()
    let field = element(app, "diff-comment-field")
    XCTAssertTrue(field.waitForExistence(timeout: 5), "a tap on a line opens the comment sheet")
    XCTAssertTrue(element(app, "diff-comment-location").label.hasPrefix("\(Self.redirect):"))
    field.typeText(text)
    element(app, "diff-comment-save").tap()
    XCTAssertTrue(card(app).waitForExistence(timeout: 5), "the comment shows under its line")
    XCTAssertTrue(element(app, "diff-review-bar").waitForExistence(timeout: 5))
  }

  private func card(_ app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", "diff-comment-card-new-")).firstMatch
  }

  private func launch() -> XCUIApplication {
    continueAfterFailure = false
    return ReusableDemo.launch([])
  }

  private func openChanges(_ app: XCUIApplication) {
    let row = element(app, "session-demo-auth")
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    row.tap()
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 10))
    app.buttons["Changes"].firstMatch.tap()
    XCTAssertTrue(element(app, "changes-dirty").waitForExistence(timeout: 10), "the Changes tab loads")
  }

  private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 10) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  private func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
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
