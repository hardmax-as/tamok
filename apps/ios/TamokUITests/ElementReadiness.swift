import XCTest

/// Waits for the state a UI test needs before it reads or taps an element.
///
/// On a loaded build machine a sheet can still be presenting, a list can still be decelerating and a host can
/// still be connecting when the next line of a test runs. `isHittable` on an element that is moving can record
/// "Failed to determine hittability … Activation point invalid", and a tap or a frame read taken mid-animation
/// lands somewhere else. These helpers poll for the condition itself with a generous but bounded deadline, so a
/// passing test continues as soon as the condition holds.
@MainActor
enum ElementReadiness {
  static let timeout: TimeInterval = 30
  private static let poll: TimeInterval = 0.2

  /// Polls `condition` until it holds or `timeout` passes, and reports whether it held.
  static func wait(timeout: TimeInterval = timeout, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
      if condition() {
        return true
      }
      if Date() >= deadline {
        return false
      }
      // Lets the run loop and the app proceed between polls.
      pause()
    }
  }

  /// Runs `action` until `condition` holds, at most `attempts` times, and reports whether it held.
  ///
  /// `for _ in 0 ..< 8 where !element.waitUntilHittable()` reads the same but never stops early: `where` only skips
  /// the body, so an element that is ready on the first pass is still asked about seven more times. Those queries take
  /// milliseconds on a fast Mac and over four seconds each on a hosted CI Mac.
  @discardableResult
  static func attempt(_ attempts: Int, until condition: @autoclosure () -> Bool, _ action: () -> Void) -> Bool {
    for _ in 0 ..< attempts {
      if condition() {
        return true
      }
      action()
    }
    return condition()
  }

  static func pause() {
    _ = XCTWaiter().wait(for: [XCTestExpectation(description: "poll")], timeout: poll)
  }
}

@MainActor
extension XCUIElement {
  /// Until the element exists and its frame is the same on two consecutive polls: no presentation, dismissal or
  /// scroll animation is moving it any more.
  func waitUntilSettled(timeout: TimeInterval = ElementReadiness.timeout) -> Bool {
    settledFrame(timeout: timeout) != nil
  }

  /// Whether a settled element is hittable now. Asks XCTest only once the frame has stopped moving and lies on
  /// screen, so it rarely queries the activation point of an element that is still animating.
  ///
  /// A sheet that is still presenting already reports its final frames, so a row can look settled while XCTest
  /// finds no hit point and records "Failed to determine hittability … Activation point invalid" as a test
  /// failure instead of returning false. That one issue means "not hittable yet" here: the caller polls again
  /// until its deadline. Every other issue still fails the test.
  var isSettledAndHittable: Bool {
    let window = XCUIApplication().windows.firstMatch
    guard exists, let frame = settledFrame(timeout: 2), window.exists, window.frame.intersects(frame), exists else {
      return false
    }
    var hittable = false
    var undetermined = false
    let options = XCTExpectedFailure.Options()
    options.isStrict = false
    options.issueMatcher = { issue in
      let matches = issue.compactDescription.contains("Failed to determine hittability")
      if matches {
        undetermined = true
      }
      return matches
    }
    XCTExpectFailure("The hit point is not ready yet; poll again", options: options) {
      hittable = isHittable
    }
    return hittable && !undetermined
  }

  /// The element's frame once it is the same on two consecutive reads. Reads it from a snapshot, which throws
  /// instead of failing the test when a form recycles the element between polls.
  ///
  /// Always reads at least twice, whatever the timeout. On a hosted CI Mac one read of a sheet over the inbox can take
  /// more than two seconds; a deadline checked after the first read then made every element on it look unsettled.
  private func settledFrame(timeout: TimeInterval) -> CGRect? {
    let deadline = Date().addingTimeInterval(timeout)
    var previous = currentFrame
    repeat {
      ElementReadiness.pause()
      let frame = currentFrame
      if let frame, frame == previous {
        return frame
      }
      previous = frame
    } while Date() < deadline
    return nil
  }

  /// The frame now, or nil while the element is missing or empty. Asks `exists` first: a snapshot of a missing element
  /// searches the whole hierarchy three times before it throws.
  private var currentFrame: CGRect? {
    guard exists, let frame = try? snapshot().frame, !frame.isEmpty else { return nil }
    return frame
  }

  /// Until the element has settled on screen and is hittable.
  func waitUntilHittable(timeout: TimeInterval = ElementReadiness.timeout) -> Bool {
    ElementReadiness.wait(timeout: timeout) { isSettledAndHittable }
  }

  /// Taps once the element has settled and is hittable, and fails the test with `file`/`line` when it never is.
  func tapWhenReady(
    timeout: TimeInterval = ElementReadiness.timeout, file: StaticString = #filePath, line: UInt = #line
  ) {
    guard waitUntilHittable(timeout: timeout) else {
      XCTFail("\(self) never became hittable", file: file, line: line)
      return
    }
    tap()
  }

  /// Until the predicate (for example `label CONTAINS ', Live'`) holds for the element.
  func waitUntil(_ format: String, _ arguments: Any..., timeout: TimeInterval = ElementReadiness.timeout) -> Bool {
    let predicate = NSPredicate(format: format, argumentArray: arguments)
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
    return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
  }
}

extension XCUIElementSnapshot {
  /// The frame of the first text in this snapshot with exactly this label.
  func frame(ofText label: String) -> CGRect? {
    if elementType == .staticText, self.label == label {
      return frame
    }
    return children.lazy.compactMap { $0.frame(ofText: label) }.first
  }
}
