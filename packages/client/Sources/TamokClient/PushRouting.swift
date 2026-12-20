import Foundation
import TamokProtocol

/// The APNs device token as the host stores it: lowercase hex, two characters per byte.
public nonisolated enum PushToken {
  public static func hex(_ token: Data) -> String {
    token.map { String(format: "%02x", $0) }.joined()
  }
}

/// Reads the parts of a Tamok push the app uses. The payload is generic (docs/STACK.md, Push):
/// `{"aps": {...}, "tamok": {"host": "<name>", "session": "<PushReference>"}}`; anything else is ignored.
public nonisolated enum PushPayloadReader {
  /// The opaque session reference (`tamok.session`), when present and well-formed. Test pushes have none.
  public static func sessionReference(in userInfo: [AnyHashable: Any]) -> String? {
    guard let tamok = userInfo["tamok"] as? [String: Any],
          let reference = tamok["session"] as? String,
          PushReference.isValid(reference)
    else {
      return nil
    }
    return reference
  }
}

/// Where a tapped notification leads, and whether a notification shows while the app is open.
public nonisolated enum PushRouting {
  /// How a notification that arrives while the app is in the foreground is shown.
  public enum Presentation: Equatable, Sendable {
    /// Nothing: the user is already looking at that session (TAM-20).
    case none
    case banner
  }

  /// The id of the session whose `PushReference` is `reference`, if the app knows it.
  public static func sessionId(for reference: String, in sessions: some Sequence<SessionSummary>) -> String? {
    sessions.first { PushReference.forSession($0.id) == reference }?.id
  }

  /// A push for the session on screen shows nothing; every other push (other sessions, test pushes)
  /// shows a banner.
  public static func presentation(reference: String?, viewing: String?) -> Presentation {
    guard let reference, let viewing else {
      return .banner
    }
    return PushReference.forSession(viewing) == reference ? .none : .banner
  }

  /// Waits until `store` knows the session behind `reference` (a cold launch has no snapshot yet), up to
  /// `timeout`. Returns its id, or nil when it did not show up: the app then shows the inbox.
  @MainActor
  public static func waitForSession(
    reference: String,
    in store: HostStore,
    timeout: Duration = .seconds(5),
    poll: Duration = .milliseconds(100)
  ) async -> String? {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while true {
      if let id = sessionId(for: reference, in: store.sessions.values) {
        return id
      }
      guard ContinuousClock.now < deadline, !Task.isCancelled else {
        return nil
      }
      try? await Task.sleep(for: poll)
    }
  }
}
