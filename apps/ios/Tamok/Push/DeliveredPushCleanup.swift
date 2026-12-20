import Foundation
import TamokClient
import TamokProtocol
import UserNotifications

/// One delivered Tamok alert on this phone: its notification identifier and the session reference it carries.
nonisolated struct DeliveredPush: Equatable, Sendable {
  var identifier: String
  var reference: String
}

/// Removes "needs you" and "failed" alerts once their session no longer needs the user, so the Lock Screen and
/// Notification Center only list what still waits. Two signals lead here:
/// - the host's silent background push (`{"aps": {"content-available": 1}, "tamok": {"clearSession": "<ref>"}}`),
///   sent when a session it alerted about resolves or closes;
/// - the live inbox, which sees the session's state over the WebSocket while the app is open.
///
/// "Is done" alerts stay until the user opens or dismisses them: they report a result, not a request.
nonisolated enum DeliveredPushCleanup {
  /// The session reference in a clear push (`tamok.clearSession`), when present and well-formed.
  static func clearReference(in userInfo: [AnyHashable: Any]) -> String? {
    guard let tamok = userInfo["tamok"] as? [String: Any],
          let reference = tamok["clearSession"] as? String,
          PushReference.isValid(reference)
    else {
      return nil
    }
    return reference
  }

  /// The session reference of a delivered session alert that asks for the user ("<agent> needs you" or
  /// "<agent> failed" in the session thread), or nil for done, CI, limit and test alerts. The visible title is the
  /// generic one the host or relay rendered (the extension replaces only what the user sees, not `userInfo`).
  static func attentionReference(in userInfo: [AnyHashable: Any]) -> String? {
    guard let reference = PushPayloadReader.sessionReference(in: userInfo),
          let aps = userInfo["aps"] as? [String: Any],
          (aps["thread-id"] as? String ?? "tamok") == "tamok",
          let title = (aps["alert"] as? [String: Any])?["title"] as? String,
          title.hasSuffix(" needs you") || title.hasSuffix(" failed")
    else {
      return nil
    }
    return reference
  }

  /// The identifiers of the delivered alerts whose session is in `references`.
  static func identifiers(of delivered: [DeliveredPush], matching references: Set<String>) -> [String] {
    delivered.filter { references.contains($0.reference) }.map(\.identifier)
  }

  /// The references of the sessions that do not need the user now, among those the app knows.
  static func resolvedReferences(_ sessions: some Sequence<SessionSummary>) -> Set<String> {
    Set(sessions.filter { !needsAttention($0.state) }.map { PushReference.forSession($0.id) })
  }

  static func needsAttention(_ state: SessionState) -> Bool {
    switch state {
    case .needsYou, .failed: true
    case .working, .idle, .done, .unknown: false
    }
  }
}

/// Reads and removes delivered notifications, so tests can swap in a fake.
protocol DeliveredNotificationsManaging {
  func deliveredAttentionPushes() async -> [DeliveredPush]
  func removeDelivered(identifiers: [String])
}

struct SystemDeliveredNotifications: DeliveredNotificationsManaging {
  func deliveredAttentionPushes() async -> [DeliveredPush] {
    await UNUserNotificationCenter.current().deliveredNotifications().compactMap { notification in
      let request = notification.request
      return DeliveredPushCleanup.attentionReference(in: request.content.userInfo).map {
        DeliveredPush(identifier: request.identifier, reference: $0)
      }
    }
  }

  func removeDelivered(identifiers: [String]) {
    guard !identifiers.isEmpty else { return }
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
  }
}

extension PushCoordinator {
  /// A clear push arrived: removes the delivered alerts for `reference`. Returns how many it removed.
  @discardableResult
  func clearDelivered(reference: String) async -> Int {
    guard PushReference.isValid(reference) else { return 0 }
    return await removeDelivered(matching: [reference])
  }

  /// The live inbox changed: removes delivered alerts whose session this app now sees as resolved. Sessions the app
  /// does not know yet (a cold launch before the first snapshot) keep their alerts.
  @discardableResult
  func reconcileDelivered(resolved references: Set<String>) async -> Int {
    guard authorization == .allowed, !references.isEmpty else { return 0 }
    return await removeDelivered(matching: references)
  }

  private func removeDelivered(matching references: Set<String>) async -> Int {
    let delivered = await deliveredNotifications.deliveredAttentionPushes()
    let stale = DeliveredPushCleanup.identifiers(of: delivered, matching: references)
    deliveredNotifications.removeDelivered(identifiers: stale)
    return stale.count
  }
}

extension AppModel {
  /// The push references of every known session that does not need the user now (for `reconcileDelivered`).
  var resolvedPushReferences: Set<String> {
    DeliveredPushCleanup.resolvedReferences(hosts.flatMap(\.store.sessions.values))
  }
}
