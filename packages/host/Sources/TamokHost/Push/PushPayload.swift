import Foundation
import TamokProtocol

/// The APNs JSON body. The visible alert is deliberately generic (docs/STACK.md "Push", App Review 4.5.4):
/// who needs you, on which host, and an opaque session reference (`PushReference`, a SHA-256 prefix of
/// the session id, because ids can contain names the user chose) so a tap can open the session. Never a
/// plaintext title, repo name, cwd, branch, prompt, preview or code. The real title and body travel only
/// sealed with the device's key (`tamok.preview`, TAM-30; see `PushMessage`).
public enum PushPayload {
  /// Apple's limit for every non-VoIP push.
  public static let maxBytes = 4096
  static let maxHostNameCharacters = 64
  static let maxSessionIDBytes = 512

  public enum Kind: Equatable, Sendable {
    case needsYou
    case failed
    /// Opt-in (`HostConfig.pushDone`): working → idle after at least `PushNotifier.minimumWorkForDone`.
    case done

    /// For host logs.
    var label: String {
      switch self {
      case .needsYou: "needs you"
      case .failed: "failed"
      case .done: "done"
      }
    }
  }

  /// "<agent> needs you" / "<agent> failed" / "<agent> is done", "on <host>". Nil if the result would
  /// exceed 4 KB.
  public static func alert(kind: Kind, agent: String, hostName: String, sessionID: String) -> Data? {
    alertMessage(kind: kind, agent: agent, hostName: hostName, sessionID: sessionID)?.payload(for: nil)
  }

  /// The alert as a message that can carry a sealed `preview` per device. Nil if even the generic alert
  /// would exceed 4 KB.
  public static func alertMessage(
    kind: Kind,
    agent: String,
    hostName: String,
    sessionID: String,
    preview: PushPreviewContent? = nil,
    action: PushActionBinding? = nil
  ) -> PushMessage? {
    guard sessionID.utf8.count <= maxSessionIDBytes else { return nil }
    let name = agentDisplayName(agent)
    let title = switch kind {
    case .needsYou: "\(name) needs you"
    case .failed: "\(name) failed"
    case .done: "\(name) is done"
    }
    let host = String(hostName.prefix(maxHostNameCharacters))
    var content = preview
    if let action {
      if content == nil {
        content = PushPreviewContent(title: title, body: "on \(host)")
      }
      content?.action = action
    }
    return PushMessage(
      body: PushBody(
        aps: .init(alert: .init(title: title, body: "on \(host)"), sound: "default", threadID: "tamok"),
        tamok: .init(host: host, session: PushReference.forSession(sessionID))
      ),
      preview: content,
      relay: RelayPushContent(kind: kind.relayKind, agent: agent, session: PushReference.forSession(sessionID))
    )
  }

  /// A silent background push (`apns-push-type: background`, priority 5) that tells the phone to remove the
  /// delivered "needs you" / "failed" alerts for one session, because it no longer needs the user:
  /// `{"aps": {"content-available": 1}, "tamok": {"host", "clearSession": "<PushReference>"}}`. It carries no
  /// title, body, sound or preview, and the session only as its opaque reference. Never sent through the relay,
  /// whose vocabulary has no such kind (docs/PUSH-RELAY.md). Nil when the session id is too long to be one.
  public static func clearMessage(sessionID: String, hostName: String) -> PushMessage? {
    guard sessionID.utf8.count <= maxSessionIDBytes else { return nil }
    var message = PushMessage(
      body: PushBody(
        aps: PushAPS(alert: nil, sound: nil, threadID: nil, contentAvailable: 1),
        tamok: PushTamok(
          host: String(hostName.prefix(maxHostNameCharacters)),
          session: nil,
          clearSession: PushReference.forSession(sessionID)
        )
      ),
      preview: nil,
      relay: nil
    )
    message.apnsPriority = "5"
    message.apnsPushType = "background"
    return message
  }

  /// The `tamok-host push-test` alert.
  public static func test(hostName: String) -> Data? {
    testMessage(hostName: hostName, preview: false)?.payload(for: nil)
  }

  /// The test alert; with `preview`, it also carries a sealed "Tamok test" preview, so the user can see
  /// that decryption on the phone works.
  public static func testMessage(hostName: String, preview: Bool) -> PushMessage? {
    let host = String(hostName.prefix(maxHostNameCharacters))
    return PushMessage(
      body: PushBody(
        aps: .init(alert: .init(title: "Tamok test", body: "from \(host)"), sound: "default", threadID: "tamok"),
        tamok: .init(host: host, session: nil)
      ),
      preview: preview ? PushPreviewContent(
        title: "Tamok test",
        body: "Encrypted preview from \(host). Only this phone can read it."
      ) : nil,
      relay: RelayPushContent(kind: .test)
    )
  }

  /// A fixed set of names, so nothing an adapter reports as `agent` is ever copied into a push.
  public static func agentDisplayName(_ agent: String) -> String {
    let lowered = agent.lowercased()
    if lowered.contains("claude") {
      return "Claude"
    }
    if lowered.contains("codex") {
      return "Codex"
    }
    if lowered.contains("opencode") {
      return "OpenCode"
    }
    if lowered.contains("gemini") || lowered.contains("antigravity") || lowered == "agy" {
      return "Gemini"
    }
    if lowered == "kimi" || lowered == "kimi-code" {
      return "Kimi"
    }
    return "Agent"
  }

  static func encode(_ body: PushBody) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(body), data.count <= maxBytes else { return nil }
    return data
  }
}

/// `{"aps": {...}, "tamok": {"host", "session"}}`.
struct PushBody: Codable, Equatable {
  var aps: PushAPS
  var tamok: PushTamok
}

struct PushAPS: Codable, Equatable {
  /// Nil only in a background push (`PushPayload.clearMessage`), which shows nothing.
  var alert: PushAlert?
  var sound: String?
  var threadID: String?
  /// 1 in a background push, so iOS wakes the app instead of showing anything.
  var contentAvailable: Int?
  /// 1 when `tamok.preview` is present, so iOS hands the push to the Notification Service Extension.
  var mutableContent: Int?
  /// APNs interruption level (`"time-sensitive"`, `"active"`, `"passive"`, TAM-255).
  var interruptionLevel: String?
  var focus: String?

  enum CodingKeys: String, CodingKey {
    case alert
    case sound
    case threadID = "thread-id"
    case contentAvailable = "content-available"
    case mutableContent = "mutable-content"
    case interruptionLevel = "interruption-level"
    case focus = "filter-criteria"
  }
}

struct PushAlert: Codable, Equatable {
  var title: String
  var body: String
}

struct PushTamok: Codable, Equatable {
  var host: String
  var session: String?
  /// The real title and body, sealed with the receiving device's key (TAM-30).
  var preview: PushPreviewEnvelope?
  /// In a background clear push only: the `PushReference` whose delivered alerts the phone removes.
  var clearSession: String?
}

extension PushPayload.Kind {
  /// The relay's name for this alert (TAM-147).
  var relayKind: RelayPushContent.Kind {
    switch self {
    case .needsYou: .needsYou
    case .failed: .failed
    case .done: .done
    }
  }

  /// The alert a state deserves by itself, or nil (`done`, `working`, `idle`, `unknown` never push; the
  /// opt-in done push depends on the transition, see `PushNotifier.transition`).
  init?(_ state: SessionState) {
    switch state {
    case .needsYou: self = .needsYou
    case .failed: self = .failed
    case .working, .idle, .done, .unknown: return nil
    }
  }
}
