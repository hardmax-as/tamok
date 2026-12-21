import Foundation

/// What the connection is doing right now. `ConnectionState` says how old the data on screen is, and keeps saying
/// "reconnecting" or "offline" from the first failure until the host answers; this says whether an attempt runs at
/// this moment, why the last one failed and when the next one starts.
public nonisolated enum ConnectionAttempt: Equatable, Sendable {
  /// Nothing to report: live, stopped, or refused by the host.
  case none
  /// An attempt is waiting for the host's first frame. `lastFailure` is why the attempt before it failed.
  case running(since: Date, lastFailure: String?)
  /// The last attempt failed; the next one starts by itself at `until`.
  case waiting(until: Date, reason: String)
  /// This device has no network. The next attempt starts when it has one.
  case noNetwork

  /// From this age an attempt counts as slow: the app says so, and a tap on Retry replaces it. A tap on a younger
  /// attempt leaves it running, so tapping again and again cannot keep a slow handshake from finishing.
  public static let slowAfter: TimeInterval = 10

  public var isRunning: Bool {
    if case .running = self {
      return true
    }
    return false
  }

  public var isWaiting: Bool {
    if case .waiting = self {
      return true
    }
    return false
  }

  /// Why the last attempt failed, as a sentence.
  public var failure: String? {
    let reason: String? = switch self {
    case .none: nil
    case let .running(_, lastFailure): lastFailure
    case let .waiting(_, reason): reason
    case .noNetwork: "This device has no network"
    }
    guard let reason, !reason.isEmpty else { return nil }
    return reason.hasSuffix(".") ? reason : reason + "."
  }

  public func isSlow(at now: Date) -> Bool {
    if case let .running(since, _) = self {
      return now.timeIntervalSince(since) >= Self.slowAfter
    }
    return false
  }

  /// What happens next, as a sentence: "Trying again in 8 s."
  public func nextStep(at now: Date) -> String? {
    switch self {
    case .none: nil
    case .running: isSlow(at: now) ? "This is taking longer than usual." : "Connecting now."
    case let .waiting(until, _): "Trying again in \(max(1, Int(until.timeIntervalSince(now).rounded(.up)))) s."
    case .noNetwork: "Tamok reconnects when it is back."
    }
  }
}

public extension HostStore {
  /// A new attempt while the state stays "reconnecting" or "offline"; otherwise `setConnection` carries it.
  func setAttempt(_ attempt: ConnectionAttempt) {
    self.attempt = attempt
  }
}

public extension HostConnection {
  /// The user asked for a connection (Retry, pull to refresh). Like `reconnectNow`, except that an attempt already
  /// under way keeps running until it is slow (`ConnectionAttempt.slowAfter`). If that attempt has already said hello,
  /// it brings the missed events, and the full snapshot waits for the next connection.
  func retryNow(forceSnapshot: Bool = false) async {
    self.forceSnapshot = self.forceSnapshot || forceSnapshot
    if let attemptStartedAt, now().timeIntervalSince(attemptStartedAt) < ConnectionAttempt.slowAfter {
      return
    }
    await reconnectNow(forceSnapshot: forceSnapshot)
  }

  /// Waits until the connection is live, up to `timeout`. Returns whether it is.
  func waitUntilLive(timeout: Duration) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !isLive, ContinuousClock.now < deadline, running, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(50))
    }
    return isLive
  }
}
