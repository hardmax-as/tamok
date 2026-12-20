import Foundation
import TamokProtocol

/// Keys, Stop and Paste with the shell instance the user saw (TAM-144). Fakes that predate the instance fall back
/// to the writes without it.
public extension HostClient {
  func paste(_: String, sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func sheetInput(
    _: TerminalSheetInput, sessionId _: String, revision _: UUID, liveID _: UUID
  ) async throws(ConnectionError) {
    throw .notConnected
  }

  func sendKey(_ key: TerminalKey, sessionId: String, terminalInstance _: UUID?) async throws(ConnectionError) {
    try await sendKey(key, sessionId: sessionId)
  }

  func interruptAndSend(_ text: String, sessionId: String, terminalInstance _: UUID?) async throws(ConnectionError) {
    try await interruptAndSend(text, sessionId: sessionId)
  }

  func paste(_ text: String, sessionId: String, terminalInstance _: UUID?) async throws(ConnectionError) {
    try await paste(text, sessionId: sessionId)
  }
}

public extension ConnectionHostClient {
  func sendKey(_ key: TerminalKey, sessionId: String) async throws(ConnectionError) {
    try await connection.sendKey(key, sessionId: sessionId)
  }

  func paste(_ text: String, sessionId: String) async throws(ConnectionError) {
    try await connection.paste(text, sessionId: sessionId)
  }

  func sheetInput(
    _ input: TerminalSheetInput, sessionId: String, revision: UUID, liveID: UUID
  ) async throws(ConnectionError) {
    try await connection.sheetInput(input, sessionId: sessionId, revision: revision, liveID: liveID)
  }

  func sendKey(_ key: TerminalKey, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError) {
    try await connection.sendKey(key, sessionId: sessionId, terminalInstance: terminalInstance)
  }

  func interruptAndSend(_ text: String, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError) {
    try await connection.interruptAndSend(text, sessionId: sessionId, terminalInstance: terminalInstance)
  }

  func paste(_ text: String, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError) {
    try await connection.paste(text, sessionId: sessionId, terminalInstance: terminalInstance)
  }
}
