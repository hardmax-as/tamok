import XCTest

/// The Changes tab against the in-app demo host (TAM-23). "Fix login redirect loop" (demo-auth) has a dirty
/// worktree with three files and PR #128 whose CI runs; "Write release notes" (demo-notes) works on main.
@MainActor
final class ChangesUITests: TimedUITestCase {
  static let redirect = "src/auth/redirect.ts"
  static let redirectTest = "src/auth/redirect.test.ts"

  func testChangesTabShowsBranchFilesPullRequestAndADiff() {
    let app = launch()
    openChanges(app, "demo-auth")
    XCTAssertEqual(element(app, "changes-branch").label, "fix/login-redirect")
    XCTAssertEqual(element(app, "changes-upstream").label, "1 ahead, 0 behind origin/fix/login-redirect")
    XCTAssertEqual(element(app, "changes-default").label, "3 ahead, 1 behind origin/main")
    XCTAssertEqual(element(app, "changes-dirty").label, "3 changed files")
    XCTAssertEqual(element(app, "changes-pr").label, "Pull request 128, open, checks running")
    XCTAssertTrue(element(app, "pr-check-e2e").exists)
    XCTAssertTrue(element(app, "changes-file-\(Self.redirect)").exists)
    XCTAssertEqual(element(app, "changes-tick-\(Self.redirect)").value as? String, "Not ticked")
    XCTAssertFalse(element(app, "commit-button").isEnabled, "nothing is ticked yet")
    shot(app, "50-changes-tab")

    element(app, "changes-file-\(Self.redirect)").tap()
    XCTAssertTrue(element(app, "diff-view").waitForExistence(timeout: 10))
    let added = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Never send a signed-in user back")).firstMatch
    XCTAssertTrue(added.waitForExistence(timeout: 10), "the diff's added line shows")
    XCTAssertTrue(added.label.hasPrefix("Added:"))
    shot(app, "51-file-diff")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(element(app, "changes-dirty").waitForExistence(timeout: 5), "back returns to the Changes tab")
  }

  func testCommitTakesTheTickedFilesThenPushIsItsOwnTap() {
    let app = launch()
    openChanges(app, "demo-auth")
    element(app, "changes-tick-\(Self.redirect)").tap()
    element(app, "changes-tick-\(Self.redirectTest)").tap()
    XCTAssertEqual(element(app, "changes-tick-\(Self.redirect)").value as? String, "Ticked")
    let message = element(app, "commit-message")
    message.tap()
    message.typeText("fix: stop the login redirect loop")
    dismissKeyboardTip(app)
    XCTAssertEqual(element(app, "commit-button").label, "Commit 2 files")
    shot(app, "52-commit-box")
    element(app, "commit-button").tap()
    // The result names the commit the Mac made: "Committed 2 files as 1a2b3c4: fix: stop the login redirect loop".
    XCTAssertTrue(waitForLabel(element(app, "changes-result"), prefix: "Committed 2 files as "))
    XCTAssertTrue(element(app, "changes-result").label.hasSuffix(": fix: stop the login redirect loop"))
    XCTAssertTrue(waitForLabel(element(app, "changes-dirty"), "1 changed file"))
    XCTAssertFalse(element(app, "changes-file-\(Self.redirect)").exists)
    XCTAssertEqual(element(app, "push-button").label, "Push 2")
    shot(app, "53-committed")
    element(app, "push-button").tap()
    XCTAssertTrue(waitForLabel(element(app, "changes-result"), "Pushed fix/login-redirect"))
    XCTAssertTrue(waitForLabel(element(app, "changes-upstream"), "0 ahead, 0 behind origin/fix/login-redirect"))
    shot(app, "54-pushed")
  }

  func testTheDefaultBranchNeedsASecondConfirmation() {
    let app = launch()
    openChanges(app, "demo-notes")
    XCTAssertEqual(element(app, "changes-branch").label, "main")
    element(app, "changes-tick-CHANGELOG.md").tap()
    let message = element(app, "commit-message")
    message.tap()
    message.typeText("docs: 2.4.0 notes")
    dismissKeyboardTip(app)
    element(app, "commit-button").tap()
    let confirm = app.buttons["confirm-default-branch"].firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 5), "committing to main asks a second time")
    XCTAssertEqual(confirm.label, "Commit to main")
    XCTAssertFalse(element(app, "changes-result").exists, "nothing was committed yet")
    shot(app, "55-confirm-main")
    confirm.tap()
    XCTAssertTrue(waitForLabel(element(app, "changes-result"), prefix: "Committed 1 file as "))
    XCTAssertTrue(waitForLabel(element(app, "changes-dirty"), "No changes"))
  }

  /// TAM-54: Working tree | Whole PR. The whole PR is the branch's commits against PR #128's base, read-only.
  func testWholePrShowsTheBranchAgainstItsBaseWithoutACommitBox() {
    let app = launch()
    openChanges(app, "demo-auth")
    XCTAssertTrue(element(app, "commit-button").exists, "the working tree has the commit box")
    app.buttons["Whole PR"].firstMatch.tap()
    XCTAssertTrue(element(app, "branch-diff-base").waitForExistence(timeout: 10))
    XCTAssertEqual(element(app, "branch-diff-base").label, "fix/login-redirect → origin/main")
    XCTAssertEqual(element(app, "branch-diff-summary").label, "3 commits · 3 files since 9c41e07d2b6a")
    XCTAssertTrue(element(app, "branch-diff-file-src/auth/session.ts").exists)
    XCTAssertFalse(element(app, "commit-button").exists, "the whole PR is read-only")
    XCTAssertFalse(element(app, "commit-message").exists)
    shot(app, "58-whole-pr")

    element(app, "branch-diff-file-src/auth/session.ts").tap()
    let added = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "return req.session?.user ?? null")).firstMatch
    XCTAssertTrue(added.waitForExistence(timeout: 10), "a tap on a file scrolls to its diff")
    XCTAssertTrue(added.label.hasPrefix("Added:"))
    shot(app, "59-whole-pr-file")

    // The file link scrolled down to its diff. Bring the picker back before tapping it.
    let workingTree = app.buttons["Working tree"].firstMatch
    XCTAssertTrue(ElementReadiness.wait(timeout: 60) {
      if workingTree.isSettledAndHittable {
        return true
      }
      app.swipeDown()
      return false
    }, "the Working tree picker is back on screen")
    workingTree.tap()
    XCTAssertTrue(element(app, "commit-button").waitForExistence(timeout: 60), "back to the working tree")
  }

  func testWholePrOnMainExplainsWhyThereIsNoComparison() {
    let app = launch()
    openChanges(app, "demo-notes")
    app.buttons["Whole PR"].firstMatch.tap()
    let unavailable = element(app, "branch-diff-unavailable")
    XCTAssertTrue(unavailable.waitForExistence(timeout: 10))
    let reason = app.staticTexts
      .matching(NSPredicate(format: "label CONTAINS %@", "no pull request to compare")).firstMatch
    XCTAssertTrue(reason.exists, "main has no PR: the host's reason shows")
    shot(app, "61-whole-pr-on-main")
  }

  /// TAM-54: an approval is never hidden. On Changes and Terminal a compact banner stands in for the card, with
  /// Review opens the exact request before Allow. Deny asks for confirmation.
  func testAPendingApprovalShowsABannerOnChangesAndTerminal() {
    let app = launch()
    openChanges(app, "demo-auth")
    let banner = element(app, "approval-banner")
    XCTAssertTrue(banner.waitForExistence(timeout: 5), "the permission shows on the Changes tab")
    XCTAssertLessThanOrEqual(banner.frame.maxY, element(app, "changes-scope").frame.minY)
    XCTAssertEqual(element(app, "approval-banner-open").label, "Needs approval: Bash. Run the test suite")
    XCTAssertFalse(element(app, "approval-card").exists, "the full card stays in Chat")
    shot(app, "62-approval-banner-changes")

    element(app, "approval-banner-deny").tap()
    let alert = app.alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 5), "Deny asks first, as on the card")
    alert.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(banner.waitForExistence(timeout: 5), "cancelled: still waiting")
    XCTAssertEqual(element(app, "session-status").label, "Needs approval")

    app.buttons["Terminal"].firstMatch.tap()
    XCTAssertTrue(banner.waitForExistence(timeout: 5), "and on the Terminal tab")
    shot(app, "63-approval-banner-terminal")
    app.buttons["Changes"].firstMatch.tap()
    XCTAssertFalse(element(app, "approval-review-allow").exists)
    element(app, "approval-banner-review").tap()
    XCTAssertTrue(element(app, "approval-review-allow").waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["npm test -- --watch=false"].isHittable)
    element(app, "approval-review-allow").tap()
    XCTAssertTrue(waitForLabel(element(app, "session-status"), "Working", timeout: 5))
    XCTAssertFalse(banner.exists, "answered: the banner goes")
    XCTAssertTrue(element(app, "changes-dirty").exists, "and the tab stays open")
    shot(app, "64-approval-banner-allowed")
  }

  func testTheBannerOpensTheFullCardInChat() {
    let app = launch()
    openChanges(app, "demo-auth")
    element(app, "approval-banner-open").tap()
    XCTAssertTrue(element(app, "approval-card").waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["npm test -- --watch=false"].exists, "the whole command shows in Chat")
    XCTAssertFalse(element(app, "approval-banner").exists)
  }

  // MARK: - Helpers

  private func launch(extra: [String] = []) -> XCUIApplication {
    continueAfterFailure = false
    return ReusableDemo.launch(extra)
  }

  private func openChanges(_ app: XCUIApplication, _ id: String) {
    let row = element(app, "session-\(id)")
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))
    for _ in 0 ..< 6 where !row.isHittable {
      element(app, "inbox").swipeUp()
    }
    row.tap()
    XCTAssertTrue(element(app, "session-status").waitForExistence(timeout: 10))
    app.buttons["Changes"].firstMatch.tap()
    XCTAssertTrue(element(app, "changes-dirty").waitForExistence(timeout: 10), "the Changes tab loads")
  }

  /// iOS shows a one-time "slide to type" keyboard tip on a fresh simulator; it is not part of the app.
  private func dismissKeyboardTip(_ app: XCUIApplication) {
    let tip = app.buttons["Continue"]
    if tip.exists {
      tip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
  }

  private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 10) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  private func waitForLabel(_ element: XCUIElement, prefix: String, timeout: TimeInterval = 10) -> Bool {
    let predicate = NSPredicate(format: "label BEGINSWITH %@", prefix)
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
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
