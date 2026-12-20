import Foundation
import TamokProtocol

extension HostStore {
  func keepStartReply(_ frame: ServerFrame) {
    switch frame {
    case let .startOptions(value): startReplies[String(value.requestId.prefix(128))] = frame
    case let .startResult(value): startReplies[String(value.requestId.prefix(128))] = frame
    default: break
    }
    if startReplies.count > 32 {
      startReplies.removeAll()
    }
  }

  func takeStartReply(_ requestId: String) -> ServerFrame? {
    startReplies.removeValue(forKey: requestId)
  }
}

public extension HostConnection {
  func readStartOptions(repoId: String, path: String) async throws(ConnectionError) -> StartOptions {
    let id = Self.requestId()
    try await write(
      .readStartOptions(requestId: id, repoId: repoId, path: path),
      id: id,
      pending: nil,
      extraTimeout: .seconds(30)
    )
    guard case let .startOptions(value)? = await store.takeStartReply(id), value.repoId == repoId,
          value.path == path
    else {
      throw .server(WireError(code: .adapterFailed, message: "The host did not return start options."))
    }
    var capped = value
    capped.targets = Array(value.targets.prefix(WireLimits.maxStartTargets))
    capped.conversations = Array(value.conversations.prefix(WireLimits.maxRecentConversations))
    return capped
  }

  func startSession(_ request: StartSessionRequest) async throws(ConnectionError) -> StartSessionResult {
    let id = Self.requestId()
    return try await launch(.startSession(requestId: id, request: request), id: id)
  }

  func startSession(_ request: StartSessionRequest, settings: StartSettings) async throws(ConnectionError)
    -> StartSessionResult
  {
    let id = Self.requestId()
    // A mode travels only in the frame an older host refuses (`ClientFrame.startPermissionSession`).
    let frame: ClientFrame = settings.permission == nil
      ? .startConfiguredSession(requestId: id, request: request, settings: settings)
      : .startPermissionSession(requestId: id, request: request, settings: settings)
    do {
      return try await launch(frame, id: id)
    } catch let .server(reason) where settings.permission != nil && reason.code == .notSupported {
      throw .server(WireError(
        code: reason.code,
        message: "Cannot start with the selected permission mode. " + reason.message
      ))
    }
  }

  func startManagedShell(place: StartPlace, shell: String, requestId: String) async throws(ConnectionError)
    -> StartSessionResult
  {
    try await launch(.startManagedShell(requestId: requestId, place: place, shell: shell), id: requestId)
  }

  func resumeKeeper(session: String, revision: String) async throws(ConnectionError) -> StartSessionResult {
    let id = Self.requestId()
    return try await launch(.resumeKeeper(requestId: id, sessionId: session, revision: revision), id: id)
  }

  func resumeSession(_ request: ResumeSessionRequest) async throws(ConnectionError) -> StartSessionResult {
    let id = Self.requestId()
    return try await launch(.resumeSession(requestId: id, request: request), id: id)
  }

  func cancelResumeClaim(_ claimID: UUID) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.cancelResumeClaim(requestId: id, claimID: claimID), id: id, pending: nil)
  }

  private func launch(_ frame: ClientFrame, id: String) async throws(ConnectionError) -> StartSessionResult {
    try await write(frame, id: id, pending: nil, extraTimeout: .seconds(90))
    guard case let .startResult(value)? = await store.takeStartReply(id), value.sessionId != nil else {
      throw .server(WireError(
        code: .adapterFailed,
        message: "The host did not confirm the new session. Check the inbox before trying again."
      ))
    }
    return value
  }
}

public extension HostClient {
  func resumeSession(_: ResumeSessionRequest) async throws(ConnectionError) -> StartSessionResult {
    throw .notConnected
  }

  func cancelResumeClaim(_: UUID) async throws(ConnectionError) {
    throw .server(WireError(code: .notSupported, message: "This host cannot cancel a pending resume."))
  }
}

public extension ConnectionHostClient {
  func resumeSession(_ request: ResumeSessionRequest) async throws(ConnectionError) -> StartSessionResult {
    try await connection.resumeSession(request)
  }

  func cancelResumeClaim(_ claimID: UUID) async throws(ConnectionError) {
    try await connection.cancelResumeClaim(claimID)
  }
}
