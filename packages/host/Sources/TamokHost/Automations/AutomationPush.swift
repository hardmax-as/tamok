import Foundation
import TamokProtocol

/// Phases of an automation run that may emit an E2E-encrypted push notice (`TAM-249`).
public enum AutomationPushPhase: String, Equatable, Sendable {
  case started
  case completed
  case failed
  case pausedQuotaGuard = "paused_quota_guard"

  var genericTitle: String {
    switch self {
    case .started: "Automation started"
    case .completed: "Automation finished"
    case .failed: "Automation failed"
    case .pausedQuotaGuard: "Automation paused"
    }
  }

  var relayKind: RelayPushContent.Kind {
    switch self {
    case .started, .completed: .done
    case .failed: .failed
    case .pausedQuotaGuard: .limit
    }
  }
}

/// Parameters for one E2E-encrypted automation push alert (`TAM-249`).
public struct AutomationPushNotice: Equatable, Sendable {
  public var phase: AutomationPushPhase
  public var rule: AutomationRule
  public var hostName: String
  public var pushPreview: Bool
  public var sessionId: String?
  public var summary: String

  public init(
    phase: AutomationPushPhase,
    rule: AutomationRule,
    hostName: String,
    pushPreview: Bool,
    sessionId: String? = nil,
    summary: String
  ) {
    self.phase = phase
    self.rule = rule
    self.hostName = hostName
    self.pushPreview = pushPreview
    self.sessionId = sessionId
    self.summary = summary
  }
}

/// Builds and sends automation push alerts through `PushNotifier` with zero plaintext session data in the visible
/// APNs payload; all rule/branch/summary details travel only in the per-device E2E-encrypted preview (`TAM-30`).
extension PushNotifier {
  static func automationMessage(_ notice: AutomationPushNotice) -> PushMessage {
    let host = String(notice.hostName.prefix(PushPayload.maxHostNameCharacters))
    let sessionRef = notice.sessionId.map(PushReference.forSession)
    let sealedPreview: PushPreviewContent? = if notice.pushPreview {
      PushPreviewContent(
        title: "Automation · \(PushPreviewText.clean(notice.rule.name, limit: 40))",
        body: PushPreviewText.clean(notice.summary, limit: PushPreviewText.maxBodyCharacters)
      ).capped
    } else {
      nil
    }
    return PushMessage(
      body: PushBody(
        aps: .init(
          alert: .init(title: notice.phase.genericTitle, body: "on \(host)"),
          sound: notice.phase == .failed ? "default" : nil,
          threadID: "tamok-automations",
          interruptionLevel: notice.phase == .failed ? "active" : "passive"
        ),
        tamok: .init(host: host, session: sessionRef)
      ),
      preview: sealedPreview,
      relay: RelayPushContent(kind: notice.phase.relayKind, agent: notice.rule.agentKind.rawValue, session: sessionRef),
      apnsPriority: notice.phase == .failed ? "10" : "5"
    )
  }

  @discardableResult
  public func sendAutomationNotice(_ notice: AutomationPushNotice) async -> [PushResult] {
    guard enabled else { return [] }
    let message = Self.automationMessage(notice)
    let collapse = "auto-" + PushReference.forSession(notice.rule.id + ":" + notice.phase.rawValue)
    let results = await sender.broadcast(message, collapseID: collapse)
    if !results.isEmpty {
      log("push (automation \(notice.phase.rawValue)): " + results.map(\.summary).joined(separator: ", "))
    }
    return results
  }
}
