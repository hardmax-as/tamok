import Foundation
import TamokProtocol

/// The composer uses the original request ID to check an uncertain delivery.
public extension HostClient {
  func checkSendReceipt(originalId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func sendToPrompt(
    _: String,
    sessionId _: String,
    revision _: UUID,
    requestId _: String
  ) async throws(ConnectionError) {
    throw .server(WireError(code: .stalePrompt, message: "Needs attention", noSessionInput: true))
  }

  func sendText(_ text: String, sessionId: String, requestId _: String) async throws(ConnectionError) {
    try await sendText(text, sessionId: sessionId)
  }

  func interruptAndSend(
    _ text: String, sessionId: String, terminalInstance: UUID?, requestId _: String
  ) async throws(ConnectionError) {
    try await interruptAndSend(text, sessionId: sessionId, terminalInstance: terminalInstance)
  }

  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String, requestId _: String
  ) async throws(ConnectionError) {
    try await submitLiveDraft(draft, typed: typed, interrupt: interrupt, sessionId: sessionId)
  }
}

public extension ConnectionHostClient {
  func checkSendReceipt(originalId: String) async throws(ConnectionError) {
    let id = UUID().uuidString.lowercased()
    try await connection.write(.readSendReceipt(requestId: id, originalId: originalId), id: id, pending: nil)
  }

  func sendToPrompt(
    _ text: String,
    sessionId: String,
    revision: UUID,
    requestId: String
  ) async throws(ConnectionError) {
    try await connection.write(
      .sendToPrompt(requestId: requestId, sessionId: sessionId, revision: revision, text: text),
      id: requestId, pending: nil
    )
  }

  func sendText(_ text: String, sessionId: String) async throws(ConnectionError) {
    try await connection.sendText(text, sessionId: sessionId)
  }

  func sendText(_ text: String, sessionId: String, requestId: String) async throws(ConnectionError) {
    try await connection.sendText(text, sessionId: sessionId, requestId: requestId)
  }

  func interruptAndSend(_ text: String, sessionId: String) async throws(ConnectionError) {
    try await connection.interruptAndSend(text, sessionId: sessionId)
  }

  func interruptAndSend(
    _ text: String, sessionId: String, terminalInstance: UUID?, requestId: String
  ) async throws(ConnectionError) {
    try await connection.interruptAndSend(
      text, sessionId: sessionId, terminalInstance: terminalInstance, requestId: requestId
    )
  }

  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String, requestId: String
  ) async throws(ConnectionError) {
    try await connection.submitLiveDraft(
      draft, typed: typed, interrupt: interrupt, sessionId: sessionId, requestId: requestId
    )
  }
}
