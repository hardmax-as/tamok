import Foundation
import TamokProtocol

/// Sources that switch models through a structured RPC/HTTP endpoint instead of terminal slash commands.
protocol DirectModelSwitchSource: SessionSource {
  func setModel(sessionID: String, change: ModelChange) async throws
}

extension OpenCodeSource: DirectModelSwitchSource {
  func send(text: String, sessionID: String) async throws {
    guard OpenCodeRecords.validID(sessionID, prefix: "ses") else { throw SourceError.unknownSession(sessionID) }
    guard let write = access()?.write else { throw SourceError.notSupported }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, text.utf8.count <= WireLimits.maxComposerCharacters else {
      throw SourceError.commandFailed("Message is empty or exceeds the maximum size.")
    }
    struct PromptBody: Encodable { let text: String }
    let body = try JSONEncoder().encode(PromptBody(text: text))
    _ = try await write("/api/session/\(sessionID)/prompt", body)
    changeSignal.signal()
  }

  func send(key: TerminalKey, sessionID: String) async throws {
    guard OpenCodeRecords.validID(sessionID, prefix: "ses") else { throw SourceError.unknownSession(sessionID) }
    guard let write = access()?.write, key == .ctrlC || key == .escape else { throw SourceError.notSupported }
    _ = try await write("/api/session/\(sessionID)/interrupt", nil)
    changeSignal.signal()
  }

  func setModel(sessionID: String, change: ModelChange) async throws {
    guard OpenCodeRecords.validID(sessionID, prefix: "ses") else { throw SourceError.unknownSession(sessionID) }
    guard change.field == .model, ModelChange.validName(change.value),
          let write = access()?.write else { throw SourceError.notSupported }
    struct ModelBody: Encodable {
      let providerID: String?
      let modelID: String
    }
    let parts = change.value.split(separator: "/", maxSplits: 1).map(String.init)
    let payload = parts.count == 2
      ? ModelBody(providerID: parts[0], modelID: parts[1])
      : ModelBody(providerID: nil, modelID: change.value)
    let body = try JSONEncoder().encode(payload)
    _ = try await write("/api/session/\(sessionID)/model", body)
    changeSignal.signal()
  }

  func answer(permissionID: String, decision: PermissionDecision, sessionID: String) async throws {
    guard OpenCodeRecords.validID(sessionID, prefix: "ses") else { throw SourceError.unknownSession(sessionID) }
    if OpenCodeRecords.validFormID(permissionID) {
      try await answerForm(formID: permissionID, decision: decision, sessionID: sessionID)
      return
    }
    guard OpenCodeRecords.validID(permissionID, prefix: "per") else { throw SourceError.stalePrompt }
    guard let access = access(), let write = access.write else { throw SourceError.notSupported }
    let (replyDecision, replyMessage) = try encodeDecision(decision)
    guard let expected = pendingSnapshots[sessionID]?[permissionID] else {
      throw SourceError.stalePrompt
    }
    // Re-verify the pending permission immediately before replying so a reused ID with different
    // action/resources cannot be approved silently.
    guard let liveBytes = try? await access.read("/api/session/\(sessionID)/permission/\(permissionID)"),
          let live = decodeSinglePermission(liveBytes),
          live.id == permissionID,
          live.sessionID == sessionID,
          live.fingerprint == expected
    else {
      pendingSnapshots[sessionID]?.removeValue(forKey: permissionID)
      throw SourceError.stalePrompt
    }
    struct ReplyBody: Encodable {
      let decision: String
      let message: String?
    }
    let body = try JSONEncoder().encode(ReplyBody(decision: replyDecision, message: replyMessage))
    _ = try await write("/api/session/\(sessionID)/permission/\(permissionID)/reply", body)
    pendingSnapshots[sessionID]?.removeValue(forKey: permissionID)
    changeSignal.signal()
  }

  private func answerForm(formID: String, decision: PermissionDecision, sessionID: String) async throws {
    guard let access = access(), let write = access.write else { throw SourceError.notSupported }
    guard let expected = pendingForms[sessionID]?[formID] else {
      throw SourceError.stalePrompt
    }
    let answerText: String = switch decision {
    case let .answer(choice):
      if let index = Int(choice), index >= 1, index <= expected.options.count {
        expected.options[index - 1]
      } else {
        choice
      }
    case let .customAnswer(text):
      text
    case .allow, .deny:
      throw SourceError.notSupported
    }
    guard !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          answerText.utf8.count <= WireLimits.maxComposerCharacters
    else {
      throw SourceError.commandFailed("Answer is empty or exceeds the maximum size.")
    }
    guard let liveBytes = try? await access.read("/api/session/\(sessionID)/form/\(formID)"),
          let live = decodeSinglePermission(liveBytes),
          live.id == formID,
          live.sessionID == sessionID,
          live.formFingerprint == expected
    else {
      pendingForms[sessionID]?.removeValue(forKey: formID)
      throw SourceError.stalePrompt
    }
    struct FormReplyBody: Encodable {
      let answer: String
    }
    let body = try JSONEncoder().encode(FormReplyBody(answer: answerText))
    _ = try await write("/api/session/\(sessionID)/form/\(formID)/reply", body)
    pendingForms[sessionID]?.removeValue(forKey: formID)
    changeSignal.signal()
  }

  private func encodeDecision(_ decision: PermissionDecision) throws -> (String, String?) {
    switch decision {
    case .allow:
      ("once", nil)
    case let .deny(message):
      ("reject", message)
    case .answer, .customAnswer:
      throw SourceError.notSupported
    }
  }

  private func decodeSinglePermission(_ data: Data) -> OpenCodeRecords.Pending? {
    if let wrapped = try? JSONDecoder().decode(OpenCodeRecords.SinglePermission.self, from: data) {
      return wrapped.data
    }
    return try? JSONDecoder().decode(OpenCodeRecords.Pending.self, from: data)
  }

  struct PendingSnapshots: Sendable {
    var permissions: [String: [String: OpenCodeRecords.PermissionFingerprint]] = [:]
    var forms: [String: [String: OpenCodeRecords.FormFingerprint]] = [:]
  }

  nonisolated func summarize(
    _ session: OpenCodeRecords.Session,
    asking: [OpenCodeRecords.Pending]?,
    waiting: [OpenCodeRecords.Pending]?,
    access: Access,
    snapshots: inout PendingSnapshots
  ) -> SessionSummary {
    if let askingList = asking {
      let sessionPerms = askingList.filter { $0.sessionID == session.id }
      if let first = sessionPerms.first {
        if access.write != nil {
          var map: [String: OpenCodeRecords.PermissionFingerprint] = [:]
          for item in sessionPerms where OpenCodeRecords.validID(item.id, prefix: "per") {
            map[item.id] = item.fingerprint
          }
          if !map.isEmpty {
            snapshots.permissions[session.id] = map
          }
        }
        let request = access.write != nil
          ? first.permissionRequest(credentials: access.credentials, askedAt: session.updatedDate)
          : nil
        return session.summary(
          state: .needsYou(reason: .permission),
          credentials: access.credentials,
          capabilities: access.capabilities,
          pendingPermission: request
        )
      }
    }
    if let waitingList = waiting {
      let sessionForms = waitingList.filter { $0.sessionID == session.id }
      if let first = sessionForms.first {
        if access.write != nil {
          var map: [String: OpenCodeRecords.FormFingerprint] = [:]
          for item in sessionForms where OpenCodeRecords.validFormID(item.id) {
            map[item.id] = item.formFingerprint
          }
          if !map.isEmpty {
            snapshots.forms[session.id] = map
          }
        }
        let request = access.write != nil
          ? first.formRequest(credentials: access.credentials, askedAt: session.updatedDate)
          : nil
        return session.summary(
          state: .needsYou(reason: .question),
          credentials: access.credentials,
          capabilities: access.capabilities,
          pendingPermission: request
        )
      }
    }
    let state: SessionState = asking == nil || waiting == nil ? .unknown : session.state
    return session.summary(state: state, credentials: access.credentials, capabilities: access.capabilities)
  }
}
