import Foundation
import TamokProtocol

// MARK: - Several machines (TAM-55)

/// A notification's session reference and optional pairing-specific Focus criterion. Older notifications
/// may include only the sender's name and preview key ID.
public nonisolated struct PushTarget: Equatable, Sendable {
  public var reference: String
  public var hostName: String?
  public var keyId: String?
  public var focus: String?

  public init(reference: String, hostName: String? = nil, keyId: String? = nil, focus: String? = nil) {
    self.reference = reference
    self.hostName = hostName
    self.keyId = keyId
    self.focus = focus
  }
}

/// One paired machine as push routing sees it.
public nonisolated struct PushRoutingHost: Equatable, Sendable {
  public var id: String
  /// Every name the machine may sign a push with: its name at pairing and its current one.
  public var names: [String]
  public var pushKeyId: String?
  public var sessionIds: [String]

  public init(id: String, names: [String], pushKeyId: String?, sessionIds: [String]) {
    self.id = id
    self.names = names
    self.pushKeyId = pushKeyId
    self.sessionIds = sessionIds
  }
}

public nonisolated extension PushPayloadReader {
  /// The session reference with the sender's name and preview key id, when the push has a reference.
  static func target(in userInfo: [AnyHashable: Any], displayedFocus: String? = nil) -> PushTarget? {
    guard let reference = sessionReference(in: userInfo), let tamok = userInfo["tamok"] as? [String: Any] else {
      return nil
    }
    let host = (tamok["host"] as? String).map { String($0.prefix(64)) }
    let keyId = ((tamok["preview"] as? [String: Any])?["kid"] as? String)
      .flatMap { $0.utf8.count == PushPreviewKey.idLength ? $0 : nil }
    let criterion = (userInfo["aps"] as? [String: Any])?["filter-criteria"]
    let displayed = displayedFocus.flatMap { $0.isEmpty ? nil : $0 }
    let focus = criterion as? String ?? displayed
    guard criterion == nil || criterion is String, displayed == nil || focus == displayed,
          focus.map(PushReference.isValid) ?? true else { return nil }
    return PushTarget(reference: reference, hostName: host, keyId: keyId, focus: focus)
  }
}

public nonisolated extension PushRouting {
  /// A Focus criterion identifies one pairing, even before its sessions arrive. For older alerts, the
  /// preview key and host name break ties between matching sessions in pairing order.
  static func sessionKey(for target: PushTarget, in hosts: [PushRoutingHost]) -> HostSessionKey? {
    if let focus = target.focus {
      let pairings = hosts.filter { host in
        guard let id = host.pushKeyId else { return false }
        return PushReference.focus(pairingKeyID: id, sessionReference: target.reference) == focus
      }
      guard pairings.count == 1, let host = pairings.first, target.keyId == nil || target.keyId == host.pushKeyId,
            let session = host.sessionIds.first(where: { PushReference.forSession($0) == target.reference })
      else { return nil }
      return HostSessionKey(hostId: host.id, sessionId: session)
    }
    let matches = hosts.compactMap { host -> (host: PushRoutingHost, sessionId: String)? in
      host.sessionIds.first { PushReference.forSession($0) == target.reference }.map { (host, $0) }
    }
    let byKey = matches.first { target.keyId != nil && $0.host.pushKeyId == target.keyId }
    let byName = matches.first { match in target.hostName.map { match.host.names.contains($0) } ?? false }
    return (byKey ?? byName ?? matches.first).map { HostSessionKey(hostId: $0.host.id, sessionId: $0.sessionId) }
  }

  /// A push about the session on screen (on its machine) shows nothing; every other push shows a banner.
  static func presentation(
    target: PushTarget?,
    viewing: HostSessionKey?,
    hosts: [PushRoutingHost]
  ) -> Presentation {
    guard let target, let viewing else {
      return .banner
    }
    if let resolved = sessionKey(for: target, in: hosts) {
      return resolved == viewing ? .none : .banner
    }
    if target.focus != nil {
      return .banner
    }
    return presentation(reference: target.reference, viewing: viewing.sessionId)
  }

  /// Waits until one of the machines knows the session behind `target` (after a cold launch no snapshot has
  /// arrived yet), up to `timeout`. Nil when it never shows up: the app then shows the inbox.
  @MainActor
  static func waitForSession(
    target: PushTarget,
    hosts: () -> [PushRoutingHost],
    timeout: Duration = .seconds(5),
    poll: Duration = .milliseconds(100)
  ) async -> HostSessionKey? {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while true {
      if let key = sessionKey(for: target, in: hosts()) {
        return key
      }
      guard ContinuousClock.now < deadline, !Task.isCancelled else {
        return nil
      }
      try? await Task.sleep(for: poll)
    }
  }
}
