import Foundation
import TamokProtocol

/// Live typing (TAM-133, LiveDraft.swift). Each call sends once on the current transport and waits for its
/// receipt; nothing is queued while disconnected or replayed after a reconnect.
public extension HostConnection {
  /// One edit of the composer's draft, typed into the terminal's input line without Enter. Not shown as a pending
  /// write: the composer shows the live indicator instead.
  func liveDraft(_ draft: LiveDraft, sessionId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.liveDraft(requestId: id, sessionId: sessionId, draft: draft), id: id, pending: nil)
  }

  /// Send for a live draft: the host completes the input line and presses Enter (after Esc when `interrupt`).
  /// `requestId`: the caller's ID for this message, kept across its attempts (TAM-182); a new one when nil.
  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String, requestId: String? = nil,
    recipient: TextRecipient? = nil
  ) async throws(ConnectionError) {
    let id = requestId ?? Self.requestId()
    try await write(
      .submitLiveDraft(
        requestId: id, sessionId: sessionId, draft: draft, typed: typed, interrupt: interrupt, recipient: recipient
      ),
      id: id,
      pending: PendingWrite(
        id: id, sessionId: sessionId, kind: interrupt ? .interruptAndSend : .text, startedAt: now()
      ),
      extraTimeout: interrupt ? Self.interruptAllowance : .zero
    )
  }
}

public extension ConnectionHostClient {
  func liveDraft(_ draft: LiveDraft, sessionId: String) async throws(ConnectionError) {
    try await connection.liveDraft(draft, sessionId: sessionId)
  }

  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String
  ) async throws(ConnectionError) {
    try await connection.submitLiveDraft(draft, typed: typed, interrupt: interrupt, sessionId: sessionId)
  }
}
