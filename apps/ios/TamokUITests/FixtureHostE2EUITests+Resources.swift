import XCTest

extension FixtureHostE2EUITests {
  func testSessionReportsTheFixtureBackendsCPUAndMemory() async throws {
    let app = launchPaired()
    let sort = element(app, "inbox-sort-menu")
    for choice in ["Most CPU", "Most memory"] {
      sort.tap()
      let option = app.buttons[choice]
      XCTAssertTrue(option.waitForExistence(timeout: 5))
      option.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", choice), object: sort)
      await fulfillment(of: [selected], timeout: 5)
    }
    open(app, "fixture:docs")
    let figures = element(app, "session-resources")
    XCTAssertTrue(figures.waitForExistence(timeout: 15))
    // CPU arrives on the second sample; the first sample already has memory.
    // The fixture host process may also report its own listening port (TAM-245).
    let pattern = "CPU [0-9]+ percent, memory [0-9.,]+ (mega|giga)bytes?(, listening on .*)?"
    let measured = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label MATCHES %@", pattern),
      object: figures
    )
    await fulfillment(of: [measured], timeout: 15)
    let state = try await host.state()
    XCTAssertTrue(state.writes.isEmpty)
  }
}
