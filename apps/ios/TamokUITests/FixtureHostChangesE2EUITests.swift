import XCTest

/// E2E for the Changes tab (TAM-23) against a real `tamok-host serve --fixtures`: "Refactor auth middleware"
/// (fixture:auth) reads a throwaway git repository the host seeded in its /tmp data directory, with three
/// changed files, and its PR card comes from a recorded `gh pr view`. Commit and push run real git there and
/// are audited; nothing is typed into the agent. Skipped without `scripts/e2e`.
@MainActor
final class FixtureHostChangesE2EUITests: TimedUITestCase {
  private var host = FixtureHost.unset
  /// How long the app itself waits for a commit or a push. A commit starts dozens of processes; on a hosted CI Mac with
  /// a Simulator running each takes 0.5 to 1 s to start, and a whole commit took 7 to 37 s.
  private let gitWrite: TimeInterval = 70

  override func setUp() async throws {
    continueAfterFailure = false
    guard let host = FixtureHost.fromEnvironment() else {
      throw XCTSkip("Run through scripts/e2e: TAMOK_E2E_HOST and TAMOK_E2E_CODE are not set")
    }
    self.host = host
    try await host.waitUntilUp()
    try await host.post("/fixtures/reset")
  }

  /// PLAN phase 2 "Done when": a PR card with CI status from a recorded `gh` fixture, and a multi-file diff.
  func testPullRequestCardFromRecordedGhAndDiffsOfSeveralFiles() {
    let app = launchPaired()
    openChanges(app)
    XCTAssertEqual(element(app, "changes-branch").label, "feat/auth")
    XCTAssertEqual(element(app, "changes-upstream").label, "1 ahead, 0 behind origin/feat/auth")
    XCTAssertEqual(element(app, "changes-default").label, "2 ahead, 0 behind origin/main")
    XCTAssertEqual(element(app, "changes-pr").label, "Pull request 30, merged, checks passing")
    XCTAssertTrue(element(app, "pr-check-swift").exists)
    XCTAssertTrue(element(app, "pr-check-Proof").exists)
    shot(app, "e2e-14-changes")

    for (path, text) in [
      ("src/middleware/auth.ts", "res.clearCookie(cookieName)"),
      ("src/middleware/session.ts", "export const maxAge = 3600"),
      ("src/legacy/check.ts", "export const check"),
    ] {
      reveal(app, "changes-file-\(path)").tap()
      XCTAssertTrue(element(app, "diff-view").waitForExistence(timeout: 10))
      let line = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
      XCTAssertTrue(line.waitForExistence(timeout: 10), "\(path) shows \(text)")
      shot(app, "e2e-15-diff-\((path as NSString).lastPathComponent)")
      app.navigationBars.buttons.element(boundBy: 0).tap()
      XCTAssertTrue(element(app, "changes-dirty").waitForExistence(timeout: 5))
    }
  }

  func testCommitAndPushRunGitInTheWorktreeAndAreAudited() async throws {
    let auditBefore = try await host.state().audit.count
    let app = launchPaired()
    openChanges(app)
    reveal(app, "changes-tick-src/middleware/auth.ts").tap()
    reveal(app, "changes-tick-src/middleware/session.ts").tap()
    let message = element(app, "commit-message")
    message.tap()
    message.typeText("feat(auth): one middleware")
    dismissKeyboardTip(app)
    element(app, "commit-button").tap()
    // The host commits the stamps the phone saw and names the commit it made.
    let result = element(app, "changes-result")
    let refusal = element(app, "changes-error")
    XCTAssertTrue(ElementReadiness.wait(timeout: gitWrite) { result.exists || refusal.exists }, "no answer")
    XCTAssertFalse(refusal.exists, refusal.exists ? "refused: \(refusal.label)" : "")
    XCTAssertTrue(result.label.hasPrefix("Committed 2 files as "), result.label)
    XCTAssertTrue(result.label.hasSuffix("one middleware"), result.label)
    XCTAssertTrue(waitForLabel(element(app, "changes-dirty"), "1 changed file"))
    XCTAssertTrue(waitForLabel(element(app, "changes-upstream"), "2 ahead, 0 behind origin/feat/auth"))
    shot(app, "e2e-16-committed")
    element(app, "push-button").tap()
    XCTAssertTrue(waitForLabel(
      element(app, "changes-upstream"),
      "0 ahead, 0 behind origin/feat/auth",
      timeout: gitWrite
    ))
    shot(app, "e2e-17-pushed")

    let state = try await host.state()
    // Each write's intent ("requested") comes before its outcome.
    let added = Array(state.audit.dropFirst(auditBefore))
    XCTAssertEqual(added.map(\.kind), ["commit", "commit", "push", "push"])
    XCTAssertEqual(added.map(\.result), ["requested", "ok", "requested", "ok"])
    XCTAssertEqual(added.first?.byteCount, "feat(auth): one middleware".utf8.count)
    XCTAssertTrue(state.writes.isEmpty, "nothing was typed into the agent: \(state.writes)")
  }

  /// TAM-54: Whole PR is real `git diff <merge-base>..HEAD` in the seeded repository, against the recorded PR's
  /// base: the branch's two commits (README.md, docs/auth.md), not the three uncommitted files. A read: not audited.
  func testWholePrIsTheBranchsCommitsAgainstTheRecordedBase() async throws {
    let auditBefore = try await host.state().audit.count
    let app = launchPaired()
    openChanges(app)
    app.buttons["Whole PR"].firstMatch.tap()
    XCTAssertTrue(element(app, "branch-diff-base").waitForExistence(timeout: 15))
    XCTAssertEqual(element(app, "branch-diff-base").label, "feat/auth → origin/main")
    XCTAssertTrue(element(app, "branch-diff-summary").label.hasPrefix("2 commits · 2 files since "))
    XCTAssertTrue(element(app, "branch-diff-file-README.md").exists)
    XCTAssertTrue(element(app, "branch-diff-file-docs/auth.md").exists)
    XCTAssertFalse(element(app, "branch-diff-file-src/middleware/auth.ts").exists, "uncommitted work is not in it")
    let line = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Sessions use cookies.")).firstMatch
    XCTAssertTrue(line.waitForExistence(timeout: 10))
    shot(app, "e2e-18-whole-pr")
    let state = try await host.state()
    XCTAssertEqual(state.audit.count, auditBefore, "reading the whole PR is not audited")
    XCTAssertTrue(state.writes.isEmpty)
  }

  /// TAM-54: an approval is never hidden. "Run checkout tests" waits on a permission; on its Changes tab (not a
  /// git worktree) reviewing the request and allowing it sends one audited answer to the host.
  func testTheApprovalBannerOnTheChangesTabAllowsAndIsAudited() async throws {
    let auditBefore = try await host.state().audit.count
    let app = launchPaired()
    InboxUITestNavigation.openSession(app, "fixture:tests")
    app.buttons["Changes"].firstMatch.tap()
    XCTAssertTrue(element(app, "changes-unavailable").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "approval-banner").waitForExistence(timeout: 10))
    XCTAssertTrue(element(app, "approval-banner-open").label.hasPrefix("Needs approval: Bash"))
    shot(app, "e2e-19-approval-banner")
    try await Task.sleep(for: .seconds(1))
    let untouched = try await host.state().writes.filter { $0.sessionId == "fixture:tests" }
    XCTAssertTrue(untouched.isEmpty, "nothing is answered before a tap: \(untouched)")

    XCTAssertFalse(element(app, "approval-review-allow").exists)
    element(app, "approval-banner-review").tap()
    XCTAssertTrue(element(app, "approval-review-allow").waitForExistence(timeout: 5))
    let reviewed = try await host.state().writes.filter { $0.sessionId == "fixture:tests" }
    XCTAssertTrue(reviewed.isEmpty, "review alone must not answer the request")
    element(app, "approval-review-allow").tap()
    let banner = element(app, "approval-banner")
    let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: banner)
    XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "answered: the banner goes")
    shot(app, "e2e-20-approval-banner-allowed")
    let state = try await host.state()
    let answers = state.writes.filter { $0.kind == "answer" }
    XCTAssertEqual(answers.map(\.decision), ["allow"])
    XCTAssertEqual(answers.map(\.sessionId), ["fixture:tests"])
    let audited = state.audit.dropFirst(auditBefore).filter { $0.kind == "answerPermission" }
    XCTAssertEqual(audited.map(\.result), ["requested", "ok"])
    XCTAssertEqual(audited.map(\.sessionId), ["fixture:tests", "fixture:tests"])
  }

  // MARK: - Helpers

  private func launchPaired() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = [
      "-TamokDemo", "NO",
    ] + InboxLaunch.reset + [
      "-TamokPushExplanationDismissed",
      "YES",
      "-TamokE2EHost",
      host.baseURL.absoluteString,
      "-TamokE2EPairingCode",
      host.code,
    ]
    app.launch()
    XCTAssertTrue(element(app, "inbox").waitForExistence(timeout: 20), "the app did not pair with the fixture host")
    return app
  }

  private func openChanges(_ app: XCUIApplication) {
    InboxUITestNavigation.openSession(app, "fixture:auth")
    app.buttons["Changes"].firstMatch.tap()
    let dirty = element(app, "changes-dirty")
    let unavailable = element(app, "changes-unavailable")
    XCTAssertTrue(
      ElementReadiness.wait { dirty.exists },
      "no changes. " + unavailable.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: ". ")
    )
    XCTAssertEqual(dirty.label, "3 changed files")
  }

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

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  /// "Refactor auth middleware" shows its subagents above the tabs, so the Changes tab's list starts low and a row
  /// can sit under the commit box, where a tap lands on the box. Drags the list up from just above the box until
  /// the row is clear of it.
  private func reveal(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    let target = element(app, identifier)
    XCTAssertTrue(target.waitForExistence(timeout: 10))
    let box = element(app, "commit-message")
    for _ in 0 ..< 6 {
      guard box.exists, target.frame.maxY > box.frame.minY - 24 else { break }
      let window = app.windows.firstMatch
      let start = window.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: window.frame.midX, dy: box.frame.minY - 40))
      start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)))
    }
    return target
  }
}
