import Foundation
import TamokProtocol

/// One alert before it is addressed to a device: the generic body every device gets, plus the optional
/// real title and body (TAM-30). `payload(for:)` seals the preview with that device's key, so each
/// device's payload differs and Apple sees only ciphertext. Any failure (no key, a broken key, too large)
/// falls back to the generic payload, never to plaintext.
public struct PushMessage: Equatable, Sendable {
  var body: PushBody
  let preview: PushPreviewContent?
  /// What the relay may know about this alert (TAM-147): a kind and an agent from its fixed lists and the session
  /// reference. Nil sends nothing through the relay.
  var relay: RelayPushContent?
  /// APNs `apns-priority` header (`"10"` for time-sensitive/active, `"5"` for passive, TAM-255).
  var apnsPriority = "10"
  /// APNs `apns-push-type`: `"alert"`, or `"background"` for a silent clear push (`PushPayload.clearMessage`).
  var apnsPushType = "alert"

  func applying(_ decision: NotificationDeliveryDecision) -> PushMessage {
    var copy = self
    copy.body.aps.interruptionLevel = decision.interruptionLevel
    copy.body.aps.sound = decision.sound
    copy.apnsPriority = decision.apnsPriority
    return copy
  }

  private func criterion(pairingKeyID: String?, key: PushPreviewKey?) -> String? {
    let id = pairingKeyID ?? (key?.isValid == true ? key?.id : nil)
    guard let session = body.tamok.session, let id, id.utf8.count == PushPreviewKey.idLength,
          id.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) }) else { return nil }
    return PushReference.focus(pairingKeyID: id, sessionReference: session)
  }

  /// The APNs JSON for a device with `key` (nil: generic only). Nil only if the generic alert itself
  /// exceeds 4 KB.
  public func payload(for key: PushPreviewKey?, pairingKeyID: String? = nil) -> Data? {
    var addressed = body
    addressed.aps.focus = criterion(pairingKeyID: pairingKeyID, key: key)
    if let preview, let key, pairingKeyID == nil || pairingKeyID == key.id, let envelope = PushPreviewCrypto.seal(
      preview,
      with: key
    ) {
      var sealed = addressed
      sealed.aps.mutableContent = 1
      sealed.tamok.preview = envelope
      if let data = PushPayload.encode(sealed) {
        return data
      }
    }
    return PushPayload.encode(addressed)
  }

  /// The relay request body for a device with `key` (docs/PUSH-RELAY.md): `{"v": 1, "kind", "agent", "session"?,
  /// "preview"?}`. No free text: the relay renders the visible alert itself, and the real title and body travel
  /// only sealed with the device's key. Nil when this message has no relay form.
  public func relayBody(for key: PushPreviewKey?, pairingKeyID: String? = nil) -> Data? {
    guard let relay else { return nil }
    var request = RelayPushRequest(kind: relay.kind.rawValue, agent: relay.agent, session: relay.session)
    request.focus = criterion(pairingKeyID: pairingKeyID, key: key)
    if let preview, let key, pairingKeyID == nil || pairingKeyID == key.id {
      request.preview = PushPreviewCrypto.seal(preview, with: key)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try? encoder.encode(request)
  }
}

/// The relay's fixed vocabulary for one alert (docs/PUSH-RELAY.md, the table of kinds).
struct RelayPushContent: Equatable, Sendable {
  enum Kind: String, Sendable {
    case needsYou = "needs-you"
    case failed
    case done
    case limit
    case ciFailed = "ci-failed"
    case ciRecovered = "ci-recovered"
    case test
  }

  var kind: Kind
  /// `claude`, `codex`, `opencode` or `agent`.
  var agent: String
  var session: String?

  init(kind: Kind, agent: String = "agent", session: String? = nil) {
    self.kind = kind
    self.agent = Self.relayAgent(agent)
    self.session = session.flatMap { PushReference.isValid($0) ? $0 : nil }
  }

  /// The relay's agent id for anything an adapter reports, through the same fixed mapping as the visible alert.
  static func relayAgent(_ agent: String) -> String {
    switch PushPayload.agentDisplayName(agent) {
    case "Claude": "claude"
    case "Codex": "codex"
    case "OpenCode": "opencode"
    default: "agent"
    }
  }
}

private struct RelayPushRequest: Encodable {
  var v = 1
  var kind: String
  var agent: String
  var session: String?
  var focus: String?
  var preview: PushPreviewEnvelope?
}
