import Foundation
import Synchronization

/// The one switch for every GitHub request the host makes on the user's behalf: PR badges in the inbox
/// (`PullRequestProvider`) and PR details in Changes (`PullRequestDetailCache`). A lookup sends the repository,
/// branch name and timing to GitHub, so it runs only after the user turned `githubLookups` on. Off by default,
/// including for a config.json that never had the key; the phone asks once (`HostSettings.githubLookupsUndecided`).
public final class GitHubLookups: Sendable {
  private struct State {
    var allowed: Bool
    var observers: [@Sendable (Bool) async -> Void] = []
  }

  private let state: Mutex<State>

  public init(allowed: Bool) {
    state = Mutex(State(allowed: allowed))
  }

  /// Fixture mode: the readers talk to a fake `gh`, never GitHub.
  public static func fixtures() -> GitHubLookups {
    GitHubLookups(allowed: true)
  }

  public var isAllowed: Bool {
    state.withLock { $0.allowed }
  }

  /// Turns lookups on or off now and tells the observers (the registry re-merges badges).
  public func set(_ allowed: Bool) async {
    let observers = state.withLock { state -> [@Sendable (Bool) async -> Void] in
      guard state.allowed != allowed else { return [] }
      state.allowed = allowed
      return state.observers
    }
    for observer in observers {
      await observer(allowed)
    }
  }

  func observe(_ observer: @escaping @Sendable (Bool) async -> Void) {
    state.withLock { $0.observers.append(observer) }
  }
}
