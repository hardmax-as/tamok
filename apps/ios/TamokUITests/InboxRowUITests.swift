import CoreFoundation
import XCTest

/// Inbox rows against the demo host: last activity (TAM-39), the live activity line and spinner (TAM-16),
/// PR badges (TAM-32) and the connection pill with a dropped host (TAM-21). The demo has two machines (TAM-55), so
/// the full pill is in the machines sheet behind the compact pills. Every check attaches a screenshot.
@MainActor
final class InboxRowUITests: TimedUITestCase {
  func testRowsShowActivityTimePullRequestAndPill() {
    let launchStarted = Date()
    let app = launch()
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 15))

    let laptop = app.buttons.matching(identifier: "connection-pill-demo-mbp")
      .matching(NSPredicate(format: "value == %@", "live")).firstMatch
    XCTAssertTrue(laptop.waitForExistence(timeout: 10))
    laptop.tap()
    XCTAssertTrue(element(app, "connection-sheet-done").waitForExistence(timeout: 5))
    let banner = element(app, "connection-banner-demo-mbp")
    let latencyAndPower = #".*, (<1 ms|[0-9]+ ms|[0-9]+[.][0-9] s), Battery 82 %(, .*)?"#
    XCTAssertTrue(waitForLabel(banner, "MATCHES", latencyAndPower), "pill shows latency and power")
    XCTAssertTrue(waitForLabel(banner, "BEGINSWITH", "Robin's MacBook Pro, Live · demo"))
    XCTAssertEqual(banner.value as? String, "live")
    element(app, "connection-sheet-done").tap()

    XCTAssertEqual(element(app, "activity-demo-auth").label, "awaiting permission · Run the test suite")
    XCTAssertEqual(element(app, "pr-demo-auth").label, "Pull request 128, open, checks running")
    XCTAssertEqual(element(app, "time-demo-auth").label, "now", "a session waiting for you is 'now'")
    // DemoHost dates this activity 12 minutes before its creation during launch. A live row may
    // cross a minute while the test runs; only allow ages possible between launch and this read.
    let ciTime = element(app, "time-demo-ci").label
    let elapsed = Date().timeIntervalSince(launchStarted)
    let expectedMinutes = 12 ... (12 + Int(elapsed / 60))
    XCTAssertTrue(
      expectedMinutes.map { "\($0) min" }.contains(ciTime),
      "CI activity must be within \(expectedMinutes) min after \(elapsed) s, got \(ciTime)"
    )
    XCTAssertEqual(element(app, "pr-demo-ci").label, "Pull request 131, open, checks failing, 2 checks")
    shot(app, "30-inbox-rows")

    let parser = element(app, "session-demo-parser")
    ElementReadiness.attempt(6, until: parser.isHittable) {
      app.swipeUp()
    }
    XCTAssertEqual(element(app, "activity-demo-parser").label, "$ swift test --filter ConfigParserTests")
    XCTAssertEqual(element(app, "time-demo-parser").label, "now")
    let notes = element(app, "time-demo-notes")
    XCTAssertTrue(notes.waitForExistence(timeout: 5))
    let clock = NSPredicate(format: "SELF MATCHES %@", "(yesterday )?[0-9]{2}:[0-9]{2}")
    XCTAssertTrue(clock.evaluate(with: notes.label), "two hours ago reads as a clock time, got \(notes.label)")
    XCTAssertFalse(element(app, "activity-demo-notes").exists, "an idle session has no activity line")
    XCTAssertEqual(element(app, "pr-demo-notes").label, "Pull request 120, merged, checks passing")
    shot(app, "31-inbox-rows-scrolled")
    let card = XCTAttachment(screenshot: parser.screenshot())
    card.name = "31b-working-row"
    card.lifetime = .keepAlways
    add(card)
  }

  /// The demo laptop drops after the test observes its live state. Its pill turns red and its sheet shows "Lost since"
  /// and Retry; the Mac mini stays live and the last known rows stay on screen. Dark appearance, so both moods have a
  /// pill screenshot.
  func testDroppedHostIsObvious() {
    let app = launch(extra: ["-TamokDemoDropOnDemand", "YES", "-TamokAppearance", "dark"])
    let (pill, miniPill) = liveDemoPills(app)
    shot(app, "32-pill-live-dark")
    Self.dropDemoHost()
    assertDroppedHost(app, laptopPill: pill, miniPill: miniPill)
  }

  private func liveDemoPills(_ app: XCUIApplication) -> (laptop: XCUIElement, mini: XCUIElement) {
    let laptopRow = element(app, "session-demo-auth")
    let miniRow = element(app, "session-mini-backup")
    let laptopRowLoaded = laptopRow.waitForExistence(timeout: 15)
    XCTAssertTrue(laptopRowLoaded, accessibilityDiagnostic(laptopRow, identifier: "session-demo-auth"))
    let miniRowLoaded = miniRow.waitForExistence(timeout: 15)
    XCTAssertTrue(miniRowLoaded, accessibilityDiagnostic(miniRow, identifier: "session-mini-backup"))

    let pill = uniqueElement(app.buttons, identifier: "connection-pill-demo-mbp", type: "button")
    let miniPill = uniqueElement(app.buttons, identifier: "connection-pill-demo-mini", type: "button")
    let liveLabel = pill.label
    let laptopIsLive = liveLabel.contains(", Live · demo") && (pill.value as? String) == "live"
    XCTAssertTrue(laptopIsLive, accessibilityDiagnostic(pill, identifier: "connection-pill-demo-mbp"))
    let miniIsLive = (miniPill.value as? String) == "live"
    XCTAssertTrue(miniIsLive, accessibilityDiagnostic(miniPill, identifier: "connection-pill-demo-mini"))
    return (pill, miniPill)
  }

  private func assertDroppedHost(
    _ app: XCUIApplication, laptopPill pill: XCUIElement, miniPill: XCUIElement
  ) {
    let laptopDropped = waitForValue(pill, "dropped", timeout: 30)
    XCTAssertTrue(laptopDropped, accessibilityDiagnostic(pill, identifier: "connection-pill-demo-mbp"))
    let miniStayedLive = (miniPill.value as? String) == "live"
    XCTAssertTrue(miniStayedLive, accessibilityDiagnostic(miniPill, identifier: "connection-pill-demo-mini"))
    shot(app, "33-pill-dropped-dark")
    pill.tap()
    let done = uniqueElement(app.buttons, identifier: "connection-sheet-done", type: "button")
    let banner = uniqueElement(
      app.descendants(matching: .any), identifier: "connection-banner-demo-mbp", type: "identified element"
    )
    let bannerShowsLostSince = waitForLabel(banner, "CONTAINS", "Lost since", timeout: 30)
    XCTAssertTrue(bannerShowsLostSince, accessibilityDiagnostic(banner, identifier: "connection-banner-demo-mbp"))
    let bannerNamesLaptop = waitForLabel(banner, "BEGINSWITH", "Robin's MacBook Pro, Lost since")
    XCTAssertTrue(bannerNamesLaptop, accessibilityDiagnostic(banner, identifier: "connection-banner-demo-mbp"))
    XCTAssertFalse(banner.label.contains(" ms"), "no stale latency while dropped")
    let miniBanner = uniqueElement(
      app.descendants(matching: .any), identifier: "connection-banner-demo-mini", type: "identified element"
    )
    let miniBannerIsLive = waitForValue(miniBanner, "live")
    XCTAssertTrue(miniBannerIsLive, accessibilityDiagnostic(miniBanner, identifier: "connection-banner-demo-mini"))
    let retry = uniqueElement(app.buttons, identifier: "connection-banner-demo-mbp-retry", type: "button")
    let retryExists = retry.waitForExistence(timeout: 5)
    XCTAssertTrue(retryExists, accessibilityDiagnostic(retry, identifier: "connection-banner-demo-mbp-retry"))
    shot(app, "33b-pill-dropped-sheet-dark")
    done.tap()
    XCTAssertTrue(element(app, "session-demo-auth").waitForExistence(timeout: 5), "the last known rows stay visible")
  }

  // MARK: - Helpers

  private func launch(extra: [String] = []) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-TamokDemo", "YES"] + InboxLaunch.reset + extra
    app.launch()
    return app
  }

  /// Triggers the app's DEBUG-only drop control after the test has observed the live state.
  private static func dropDemoHost() {
    let name = CFNotificationName("com.hardmax.tamok.uitest.drop-demo-host" as CFString)
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, nil, nil, true)
  }

  private func uniqueElement(_ query: XCUIElementQuery, identifier: String, type: String) -> XCUIElement {
    let matches = query.matching(identifier: identifier)
    let first = matches.firstMatch
    guard first.waitForExistence(timeout: 5) else {
      XCTFail("Expected one AX element; AX id=\(identifier) type=\(type) value=missing")
      return first
    }
    let count = matches.count
    guard count == 1 else {
      let details = matches.allElementsBoundByIndex.map {
        accessibilityDiagnostic($0, identifier: identifier)
      }.joined(separator: "; ")
      XCTFail("Expected one AX element, found \(count); \(details)")
      return first
    }
    return first
  }

  private func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 10) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  private func waitForLabel(
    _ element: XCUIElement, _ comparison: String, _ label: String, timeout: TimeInterval = 10
  ) -> Bool {
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label \(comparison) %@", label), object: element
    )
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }

  private func accessibilityDiagnostic(_ element: XCUIElement, identifier: String) -> String {
    "AX id=\(identifier) type=\(element.elementType) value=\(element.value ?? "missing")"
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
