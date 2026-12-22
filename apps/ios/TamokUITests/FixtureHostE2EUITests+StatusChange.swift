import XCTest

/// When the screen showed a status change, from the POST to the end of the screenshot that shows it.
@MainActor
private struct StatusChange {
  static let limit = Duration.seconds(1)

  let color: FixtureStatusEdge.EdgeColor
  let frame: FixtureStatusEdge.Frame
  let started: ContinuousClock.Instant
  let posted: ContinuousClock.Instant
  /// The start of the last screenshot that still showed the old edge, or zero.
  let lowerBound: Duration

  var upperBound: Duration {
    started.duration(to: frame.finished)
  }

  var isShown: Bool {
    frame.color == color
  }

  /// The edge showed, but the screenshot began before the limit and ended after it.
  var isUndecided: Bool {
    isShown && lowerBound < Self.limit && upperBound >= Self.limit
  }

  var timing: String {
    "POST \(started.duration(to: posted)), visible edge in [\(lowerBound), \(upperBound)], "
      + "screenshot \(frame.duration)"
  }
}

extension FixtureHostE2EUITests {
  /// PLAN "Done when": ≥ 3 sessions from 2 sources, and a status change on screen within 1 s.
  func testInboxListsFixtureSessionsFromTwoSourcesAndShowsAStatusChangeWithinOneSecond() async throws {
    // Alphabetical agent groups keep the auth row in the same place when its state and activity time change.
    let app = launchPaired(arguments: ["-inboxMode", "agent", "-inboxSort", "nameAZ", "-TamokAppearance", "light"])
    for id in ["fixture:auth", "fixture:tests", "fixture:docs", "fixture-herdr:deploy", "fixture-herdr:pick"] {
      XCTAssertTrue(element(app, "session-\(id)").waitForExistence(timeout: 15), "missing \(id)")
    }
    XCTAssertTrue(waitForLive(element(app, "connection-banner")))
    let row = app.buttons["session-fixture:auth"].firstMatch
    let probe = FixtureStatusEdge(row: row, inbox: app.scrollViews["inbox"], screen: app.frame)
    XCTAssertTrue(row.label.contains("Working"))
    let original = try probe.capture()
    attach(original.screenshot, "e2e-01-inbox")
    XCTAssertEqual(original.color, .working, "the auth row's green edge must be on screen before the POST")

    // A screenshot that ends after the limit and shows the new edge does not say on which side of it the edge appeared.
    // Only then is the change measured again, from the other colour.
    var change = try await measureStatusChange(to: .needsYou, on: probe, captureTime: original.duration)
    attach(change.frame.screenshot, "e2e-02-status-changed")
    for next in [FixtureStatusEdge.EdgeColor.working, .needsYou] where change.isUndecided {
      change = try await measureStatusChange(to: next, on: probe, captureTime: change.frame.duration)
      attach(change.frame.screenshot, "e2e-02-status-changed-again")
    }
    XCTContext.runActivity(named: change.timing) { _ in }
    XCTAssertTrue(change.isShown, "no new edge. \(change.timing)")
    // The end of the screenshot is the conservative upper bound: the edge was on screen before it.
    XCTAssertLessThan(change.upperBound, StatusChange.limit, change.timing)

    let label = row.label
    XCTAssertTrue(label.contains(change.color == .needsYou ? "Needs you" : "Working"), label)
    XCTAssertTrue(probe.isOnEdge(of: row.frame), "the sampled edge must still belong to the auth row")
  }

  /// Posts the status and takes screenshots until one shows its edge. One takes about 0.5 s on a hosted CI Mac: taken
  /// at
  /// once, the first is over before the edge changes and the second ends past the limit. Where fewer than three fit
  /// within the limit, the first therefore waits, and still has half its own time to spare at the end.
  private func measureStatusChange(
    to color: FixtureStatusEdge.EdgeColor, on probe: FixtureStatusEdge, captureTime: Duration
  ) async throws -> StatusChange {
    let state = color == .needsYou ? "needsYouInput" : "working"
    let started = ContinuousClock.now
    try await host.post("/fixtures/sessions/state", json: ["sessionId": "fixture:auth", "state": state])
    let posted = ContinuousClock.now
    if captureTime * 3 > StatusChange.limit {
      try await Task.sleep(until: started + StatusChange.limit - captureTime * 1.5, clock: .continuous)
    }
    var lowerBound = Duration.zero
    var frame = try probe.capture()
    while frame.color != color, started.duration(to: frame.finished) < .seconds(3) {
      if frame.color != .other {
        lowerBound = started.duration(to: frame.started)
      }
      frame = try probe.capture()
    }
    return StatusChange(color: color, frame: frame, started: started, posted: posted, lowerBound: lowerBound)
  }
}
