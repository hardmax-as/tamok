import Foundation
import TamokProtocol

/// One message from the composer: its ID, kept to check an uncertain delivery, and the conversation it was written for,
/// set when the user left the app since the tap (TextRecipient).
public nonisolated struct ComposerRequest: Equatable, Sendable {
  public let id: String
  public let recipient: TextRecipient?

  public init(id: String, recipient: TextRecipient? = nil) {
    self.id = id
    self.recipient = recipient
  }
}

/// The composer uses the original request ID to check an uncertain delivery.
public extension HostClient {
  func checkSendReceipt(originalId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func sendText(
    _ text: String, sessionId: String, request _: ComposerRequest
  ) async throws(ConnectionError) {
    try await sendText(text, sessionId: sessionId)
  }

  func interruptAndSend(
    _ text: String, sessionId: String, terminalInstance: UUID?, request _: ComposerRequest
  ) async throws(ConnectionError) {
    try await interruptAndSend(text, sessionId: sessionId, terminalInstance: terminalInstance)
  }

  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String, request _: ComposerRequest
  ) async throws(ConnectionError) {
    try await submitLiveDraft(draft, typed: typed, interrupt: interrupt, sessionId: sessionId)
  }
}

public extension ConnectionHostClient {
  func checkSendReceipt(originalId: String) async throws(ConnectionError) {
    let id = UUID().uuidString.lowercased()
    try await connection.write(.readSendReceipt(requestId: id, originalId: originalId), id: id, pending: nil)
  }

  func sendText(_ text: String, sessionId: String) async throws(ConnectionError) {
    try await connection.sendText(text, sessionId: sessionId)
  }

  func sendText(
    _ text: String, sessionId: String, request: ComposerRequest
  ) async throws(ConnectionError) {
    try await connection.sendText(text, sessionId: sessionId, requestId: request.id, recipient: request.recipient)
  }

  func interruptAndSend(_ text: String, sessionId: String) async throws(ConnectionError) {
    try await connection.interruptAndSend(text, sessionId: sessionId)
  }

  func interruptAndSend(
    _ text: String, sessionId: String, terminalInstance: UUID?, request: ComposerRequest
  ) async throws(ConnectionError) {
    try await connection.interruptAndSend(
      text, sessionId: sessionId, terminalInstance: terminalInstance, requestId: request.id,
      recipient: request.recipient
    )
  }

  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String, request: ComposerRequest
  ) async throws(ConnectionError) {
    try await connection.submitLiveDraft(
      draft, typed: typed, interrupt: interrupt, sessionId: sessionId, requestId: request.id,
      recipient: request.recipient
    )
  }
}
