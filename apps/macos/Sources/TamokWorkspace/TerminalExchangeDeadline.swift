import Foundation

/// Each explicit socket owns one deadline. Only a received update or completed send starts the next wait.
final class TerminalExchangeDeadline {
  enum Wait: String, Error {
    case selection = "This Mac timed out sending the terminal selection."
    case update = "This Mac timed out waiting for a terminal update."
    case turn = "This Mac timed out returning a terminal turn."

    var message: String {
      rawValue + " Enter interactive mode again."
    }
  }

  private(set) var wait = Wait.selection
  private(set) var deadline: ContinuousClock.Instant

  init(at now: ContinuousClock.Instant = .now) {
    deadline = now + .seconds(5)
  }

  func check(at now: ContinuousClock.Instant = .now) throws {
    guard now < deadline else { throw wait }
  }

  func begin(_ next: Wait, at now: ContinuousClock.Instant = .now) throws {
    try check(at: now)
    wait = next
    deadline = now + .seconds(5)
  }
}
