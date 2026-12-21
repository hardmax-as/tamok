import Foundation
import TamokClient

/// The words and the button of the empty inbox while no machine is live: connecting, out of reach or without a
/// network. The header's pill reads the same `ConnectionAttempt`, so the two never disagree.
struct InboxConnectionStatus: Equatable {
  enum Action: Equatable {
    case none
    case retry
    /// An attempt runs: the button says so instead of offering another one.
    case connecting
  }

  let title: String
  /// Nil shows a spinner.
  let symbol: String?
  var message: String?
  /// What happens next, under the button.
  var next: String?
  let action: Action

  /// `name`: the machine, or "your machines". `attempts`: one per machine that is not live.
  static func make(name: String, state: ConnectionState, attempts: [ConnectionAttempt], now: Date) -> Self {
    let attempt = leading(attempts, now: now)
    let slow = attempt.isSlow(at: now)
    let several = attempts.count > 1
    let advice = several
      ? "Check that they are awake and on Tailscale."
      : "Check that the machine is awake and on Tailscale."
    if state.staleSince == nil {
      return Self(
        title: "Connecting to \(name)…", symbol: nil,
        message: slow ? attempt.nextStep(at: now).map { "\($0) \(advice)" } : nil,
        action: slow ? .retry : .none
      )
    }
    if attempt == .noNetwork {
      return Self(
        title: "No network", symbol: "wifi.slash",
        message: "This iPhone is offline. Tamok connects to \(name) when it is back online.", action: .none
      )
    }
    let failure = several ? "None of your machines answered." : attempt.failure
    return Self(
      title: "Can't reach \(name)", symbol: "wifi.exclamationmark",
      message: [failure, advice].compactMap(\.self).joined(separator: " "),
      next: attempt.nextStep(at: now), action: attempt.isRunning && !slow ? .connecting : .retry
    )
  }

  /// The attempt to describe for several machines: a running one, else the one that starts first.
  private static func leading(_ attempts: [ConnectionAttempt], now: Date) -> ConnectionAttempt {
    func order(_ attempt: ConnectionAttempt) -> (Int, Date) {
      switch attempt {
      case let .running(since, _): (attempt.isSlow(at: now) ? 1 : 0, since)
      case let .waiting(until, _): (2, until)
      case .noNetwork: (3, now)
      case .none: (4, now)
      }
    }
    return attempts.min { order($0) < order($1) } ?? .none
  }
}
