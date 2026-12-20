import Foundation
import TamokProtocol

public nonisolated enum PushNotificationAction: String, Sendable {
  case approve = "tamok.review"
  case deny = "tamok.deny"
  case reply = "tamok.reply"

  public enum Effect: Equatable, Sendable {
    case review(PermissionRequest)
    case answer(String, PermissionDecision)
    case message(UUID, String)
  }

  /// Resolve the sealed offer against a fresh snapshot. The host repeats the identity check on write.
  public func effect(binding: PushActionBinding, row: SessionSummary, text: String?) -> Effect? {
    guard PushActionBinding(row) == binding else { return nil }
    switch (self, binding.subject) {
    case (.approve, .permission):
      return row.pendingPermission.map(Effect.review)
    case (.deny, let .permission(_, _, kind)) where kind != .reviewOnly:
      return binding.answerID.map { .answer($0, .deny(message: nil)) }
    case (.reply, .permission(_, _, .question)):
      guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf8.count <= WireLimits.maxComposerCharacters else { return nil }
      return binding.answerID.map { .answer($0, .answer(text)) }
    case let (.reply, .message(revision)):
      guard let text, BroadcastMessage.isValid(text) else { return nil }
      return .message(revision, text)
    default: return nil
    }
  }
}

public nonisolated struct AuthenticatedPushAction: Sendable {
  public let keyID: String
  public let binding: PushActionBinding

  public init?(userInfo: [AnyHashable: Any], key: (String) -> PushPreviewKey?) {
    guard let target = PushPayloadReader.target(in: userInfo), let keyID = target.keyId,
          let binding = PushPreviewDecoder.content(in: userInfo, key: key)?.action,
          binding.session == target.reference else { return nil }
    self.keyID = keyID
    self.binding = binding
  }

  public func resolve(in hosts: [PushRoutingHost]) -> HostSessionKey? {
    let owners = hosts.filter { $0.pushKeyId == keyID }
    guard owners.count == 1, let host = owners.first else { return nil }
    let ids = host.sessionIds.filter { PushReference.forSession($0) == binding.session }
    guard ids.count == 1, let id = ids.first else { return nil }
    return HostSessionKey(hostId: host.id, sessionId: id)
  }
}
