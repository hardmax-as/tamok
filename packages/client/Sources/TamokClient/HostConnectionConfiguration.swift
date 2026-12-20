import Foundation

public extension HostConnection {
  struct Configuration: Sendable {
    public var requestTimeout: Duration
    public var heartbeatInterval: Duration
    /// Maximum wait for the first frame, and maximum silence on a live socket.
    public var staleAfter: Duration
    public var backoffBase: Duration
    public var backoffMax: Duration
    public var jitter: Bool
    /// After this many failed attempts the banner says "Offline since …" instead of "Reconnecting…".
    public var offlineAfterAttempts: Int
    /// Asks the host for `sessionResources` (TAM-137). The host samples only while a connection asked.
    public var wantsResources = false
    /// A subscribed transcript with no frame for this long, while its session moved on, is asked for again.
    public var transcriptQuiet: Duration = .seconds(60)
    /// The shortest gap between two such asks for one session (TAM-179).
    public var transcriptResyncEvery: Duration = .seconds(120)
    /// Asks for the host's inbox groups (TAM-186): a full `groups` snapshot on connect and after each change.
    public var wantsGroups = false

    public init(
      requestTimeout: Duration = .seconds(10),
      heartbeatInterval: Duration = .seconds(15),
      staleAfter: Duration = .seconds(40),
      backoffBase: Duration = .milliseconds(500),
      backoffMax: Duration = .seconds(30),
      jitter: Bool = true,
      offlineAfterAttempts: Int = 3
    ) {
      self.requestTimeout = requestTimeout
      self.heartbeatInterval = heartbeatInterval
      self.staleAfter = staleAfter
      self.backoffBase = backoffBase
      self.backoffMax = backoffMax
      self.jitter = jitter
      self.offlineAfterAttempts = offlineAfterAttempts
    }

    /// Delay before attempt `attempt + 1` (attempt ≥ 1): base · 2^(attempt-1), capped, ±20 % jitter.
    public func backoff(attempt: Int) -> Duration {
      let exponent = min(max(attempt - 1, 0), 16)
      var delay = backoffBase * (1 << exponent)
      if delay > backoffMax {
        delay = backoffMax
      }
      return jitter ? delay * Double.random(in: 0.8 ... 1.2) : delay
    }
  }
}
