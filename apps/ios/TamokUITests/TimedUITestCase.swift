import XCTest

/// Allows time for slow accessibility queries on a loaded simulator while bounding each UI flow.
class TimedUITestCase: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    executionTimeAllowance = 8 * 60
  }
}
