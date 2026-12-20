import Foundation
import TamokProtocol

/// Parking and snoozing (TAM-138). Only from a tap in an inbox. The host keeps the state and sends it to every paired
/// device in `SessionSummary.parking`; nothing here reaches the agent. Archive parks a finished session from the
/// sheet's tap. Nothing here ends a terminal: a finished terminal is closed on the Mac.
public extension HostClient {
  func park(sessionId _: String, until _: Date?) async throws(ConnectionError) {
    throw .server(WireError(code: .notSupported, message: "This host cannot park sessions."))
  }

  func unpark(sessionId _: String) async throws(ConnectionError) {
    throw .server(WireError(code: .notSupported, message: "This host cannot park sessions."))
  }

  func archive(sessionId: String) async throws(ConnectionError) {
    try await park(sessionId: sessionId, until: nil)
  }

  func rename(sessionId _: String, title _: String?) async throws(ConnectionError) {
    throw .server(WireError(code: .notSupported, message: "This host needs an update to rename sessions."))
  }

  func close(sessionId _: String, force _: Bool) async throws(ConnectionError) {
    throw .server(WireError(code: .notSupported, message: "This host cannot close terminals remotely."))
  }
}

public extension ConnectionHostClient {
  func park(sessionId: String, until: Date?) async throws(ConnectionError) {
    try await connection.park(sessionId: sessionId, until: until)
  }

  func unpark(sessionId: String) async throws(ConnectionError) {
    try await connection.unpark(sessionId: sessionId)
  }

  /// An older host does not know the archive frame; it parks instead, which its own checks allow.
  func archive(sessionId: String) async throws(ConnectionError) {
    do {
      try await connection.archive(sessionId: sessionId)
    } catch let .server(error) where error.code == .notSupported {
      try await connection.park(sessionId: sessionId, until: nil)
    }
  }

  func rename(sessionId: String, title: String?) async throws(ConnectionError) {
    try await connection.rename(sessionId: sessionId, title: title)
  }

  func close(sessionId: String, force: Bool) async throws(ConnectionError) {
    try await connection.close(sessionId: sessionId, force: force)
  }
}

public extension HostConnection {
  func park(sessionId: String, until: Date?) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.parkSession(requestId: id, sessionId: sessionId, until: until), id: id, pending: nil)
  }

  func unpark(sessionId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.unparkSession(requestId: id, sessionId: sessionId), id: id, pending: nil)
  }

  func archive(sessionId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.archiveSession(requestId: id, sessionId: sessionId), id: id, pending: nil)
  }

  func rename(sessionId: String, title: String?) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.renameSession(requestId: id, sessionId: sessionId, title: title), id: id, pending: nil)
  }

  func close(sessionId: String, force: Bool) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.closeSession(requestId: id, sessionId: sessionId, force: force), id: id, pending: nil)
  }
}
