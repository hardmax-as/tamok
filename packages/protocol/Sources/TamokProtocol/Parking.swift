import Foundation

/// A session the user parked or snoozed in an inbox (TAM-138).
///
/// The host keeps it per user and sends it to every paired device in `SessionSummary.parking`. Parking only hides a
/// row: it never stops, signals or types into the agent. The host clears it when a snooze ends, and as soon as the
/// agent needs the user again: a permission, a question, an input prompt, or a new failure.
public struct SessionParking: Codable, Equatable, Hashable, Sendable {
  /// When the user parked or snoozed the session.
  public var since: Date
  /// The end of a snooze. Nil while the session stays parked until the user unparks it.
  public var until: Date?

  public init(since: Date, until: Date?) {
    self.since = since
    self.until = until
  }

  /// Whether an inbox hides a session in `state` at `now`. A session that needs the user always shows, even before
  /// the host has cleared its parking.
  public func hides(_ state: SessionState, at now: Date) -> Bool {
    if case .needsYou = state {
      return false
    }
    if let until, until <= now {
      return false
    }
    return true
  }
}

public extension SessionCapabilities {
  /// The host keeps parked and snoozed sessions (TAM-138, Parking.swift). Host-wide, not adapter-specific.
  static let park = SessionCapabilities(rawValue: 1 << 16)
}
