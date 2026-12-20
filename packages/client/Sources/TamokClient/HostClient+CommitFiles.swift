import Foundation
import TamokProtocol

/// Commit with the version of each ticked file the user saw (`ClientFrame.commitFiles`). Only from the Commit button.
public extension HostClient {
  func commit(sessionId _: String, message _: String, paths _: [String], confirmDefaultBranch _: Bool)
    async throws(ConnectionError)
  {
    throw .notConnected
  }

  func commit(sessionId _: String, message _: String, files _: [CommitFile], confirmDefaultBranch _: Bool)
    async throws(ConnectionError)
  {
    throw .notConnected
  }
}

public extension ConnectionHostClient {
  func commit(sessionId: String, message: String, paths: [String], confirmDefaultBranch: Bool)
    async throws(ConnectionError)
  {
    try await connection.commit(
      sessionId: sessionId, message: message, paths: paths, confirmDefaultBranch: confirmDefaultBranch
    )
  }

  func commit(sessionId: String, message: String, files: [CommitFile], confirmDefaultBranch: Bool)
    async throws(ConnectionError)
  {
    try await connection.commit(
      sessionId: sessionId, message: message, files: files, confirmDefaultBranch: confirmDefaultBranch
    )
  }
}
