import Foundation
import TamokProtocol

/// The session view's writes (TAM-17, TAM-33). Only ever called from a user's tap.
public extension HostConnection {
  /// `requestId`: the caller's ID for this message, kept across its attempts (TAM-182); a new one when nil.
  /// `recipient`: the conversation the user saw, when the message may go out after they left the app.
  func sendText(
    _ text: String, sessionId: String, requestId: String? = nil, recipient: TextRecipient? = nil
  ) async throws(ConnectionError) {
    let id = requestId ?? Self.requestId()
    try await write(
      .sendText(requestId: id, sessionId: sessionId, text: text, recipient: recipient),
      pending: PendingWrite(id: id, sessionId: sessionId, kind: .text, startedAt: now())
    )
  }

  /// `terminalInstance`: the shell the user saw when tapping. A keeper session needs it (TAM-144).
  func sendKey(
    _ key: TerminalKey,
    sessionId: String,
    terminalInstance: UUID? = nil
  ) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .sendKey(requestId: id, sessionId: sessionId, key: key, terminalInstance: terminalInstance),
      id: id, pending: PendingWrite(id: id, sessionId: sessionId, kind: .key(key), startedAt: now())
    )
  }

  func sheetInput(
    _ input: TerminalSheetInput, sessionId: String, revision: UUID, liveID: UUID
  ) async throws(ConnectionError) {
    let id = Self.requestId()
    let kind: PendingWrite.Kind = switch input {
    case let .key(key): .key(key)
    case .paste: .paste
    }
    try await write(
      .sheetInput(requestId: id, sessionId: sessionId, revision: revision, input: input), id: id,
      pending: PendingWrite(id: id, sessionId: sessionId, kind: kind, startedAt: now()), expectedLiveID: liveID
    )
  }

  func answer(
    permissionId: String,
    decision: PermissionDecision,
    sessionId: String
  ) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .answerPermission(requestId: id, sessionId: sessionId, permissionId: permissionId, decision: decision),
      pending: PendingWrite(id: id, sessionId: sessionId, kind: .answer(permissionId: permissionId), startedAt: now())
    )
  }

  /// The stop button (TAM-17): the host presses Esc, waits until the agent stops (at most 5 s), then sends
  /// `text` and Enter. One write; the timeout allows for the host's wait.
  func interruptAndSend(
    _ text: String, sessionId: String, terminalInstance: UUID? = nil, requestId: String? = nil,
    recipient: TextRecipient? = nil
  ) async throws(ConnectionError) {
    let id = requestId ?? Self.requestId()
    try await write(
      .interruptAndSend(
        requestId: id, sessionId: sessionId, text: text, terminalInstance: terminalInstance, recipient: recipient
      ),
      id: id,
      pending: PendingWrite(id: id, sessionId: sessionId, kind: .interruptAndSend, startedAt: now()),
      extraTimeout: Self.interruptAllowance
    )
  }

  /// Keys sheet → Paste (TAM-33): `text` as a bracketed paste, without Enter.
  func paste(
    _ text: String,
    sessionId: String,
    terminalInstance: UUID? = nil
  ) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .paste(requestId: id, sessionId: sessionId, text: text, terminalInstance: terminalInstance),
      id: id, pending: PendingWrite(id: id, sessionId: sessionId, kind: .paste, startedAt: now())
    )
  }

  /// The host waits up to 5 s for an interrupted agent to stop before it sends (`HostConfig.interruptWait`).
  internal static let interruptAllowance: Duration = .seconds(5)

  /// Shared by every write in HostConnection.swift.
  internal static func requestId() -> String {
    UUID().uuidString.lowercased()
  }

  internal func write(_ frame: ClientFrame, pending: PendingWrite) async throws(ConnectionError) {
    try await write(frame, id: pending.id, pending: pending)
  }
}

extension HostConnection {
  struct Subscription: Equatable {
    var transcript: Bool
    var screen: Bool
  }
}
