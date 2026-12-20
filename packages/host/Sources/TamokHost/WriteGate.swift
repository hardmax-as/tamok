import Foundation
import TamokProtocol

/// Sliding-window rate limit: at most `limit` events per `window` per key. Pure, so tests pass the time.
public struct RateLimiter: Sendable {
  public let limit: Int
  public let window: Duration
  private var events: [String: [ContinuousClock.Instant]] = [:]

  public init(limit: Int = 5, window: Duration = .seconds(10)) {
    self.limit = limit
    self.window = window
  }

  /// Records an event and returns true, or returns false (and records nothing) when over the limit.
  public mutating func allow(_ key: String, at now: ContinuousClock.Instant = .now) -> Bool {
    var recent = events[key, default: []].filter { now - $0 < window }
    guard recent.count < limit else {
      events[key] = recent
      return false
    }
    recent.append(now)
    events[key] = recent
    return true
  }
}

/// Server-wide gate for writes: the per-session rate limit and the idempotency cache that guarantees one
/// `writeResult` per `requestId` even when a client resends after a reconnect.
public actor WriteGate {
  public enum Admission: Equatable, Sendable {
    case proceed
    /// The request was seen before; resend this result without running the write again.
    case duplicate(WireError?)
    case rateLimited
  }

  private var inFlight: [String: [CheckedContinuation<Admission, Never>]] = [:]
  private var limiter: RateLimiter
  private var results: [String: WireError?] = [:]
  private var order: [String] = []
  private let maxRemembered = 512

  var waitingDuplicates: Int {
    inFlight.values.reduce(0) { $0 + $1.count }
  }

  public init(limiter: RateLimiter = RateLimiter()) {
    self.limiter = limiter
  }

  public func admit(deviceId: String, requestId: String, sessionId: String) async -> Admission {
    let key = deviceId + "\u{0}" + requestId
    if let previous = results[key] {
      return .duplicate(previous)
    }
    if inFlight[key] != nil {
      return await withCheckedContinuation { inFlight[key]?.append($0) }
    }
    guard limiter.allow(sessionId) else { return .rateLimited }
    inFlight[key] = []
    return .proceed
  }

  /// Includes only finished writes from this device. A missing, expired or in-flight result is unknown.
  func receipt(deviceId: String, originalId: String) -> WireError? {
    guard let outcome = results[deviceId + "\u{0}" + originalId] else {
      return WireError(code: .adapterFailed, message: "Unknown, check the session")
    }
    return outcome
  }

  public func record(deviceId: String, requestId: String, result: WireError?) {
    let key = deviceId + "\u{0}" + requestId
    for waiter in inFlight.removeValue(forKey: key) ?? [] {
      waiter.resume(returning: .duplicate(result))
    }
    if results.updateValue(result, forKey: key) == nil {
      order.append(key)
    }
    if order.count > maxRemembered {
      results.removeValue(forKey: order.removeFirst())
    }
  }
}
