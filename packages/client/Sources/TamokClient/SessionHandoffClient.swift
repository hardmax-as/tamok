import Foundation
import Synchronization
import TamokProtocol

/// Errors returned by `SessionHandoffClient`.
public nonisolated enum SessionHandoffClientError: Error, Equatable, Sendable {
  case unauthorized
  case forbidden(String?)
  case notFound(String?)
  case validationFailed(String)
  case payloadTooLarge(String)
  case conflict(String)
  case hostUnreachable(String)
  case unexpectedResponse(Int)
  /// The app must be updated before it writes again (`WriteGate`). Nothing was sent.
  case updateRequired

  public var message: String {
    switch self {
    case .unauthorized:
      "This device's pairing token was rejected. Pair with the host again."
    case let .forbidden(detail):
      detail ?? "The host refused this handoff request. Check host access and repository catalog."
    case let .notFound(detail):
      detail ?? "The requested session or repository was not found on the host."
    case let .validationFailed(detail):
      detail
    case let .payloadTooLarge(detail):
      detail
    case let .conflict(detail):
      detail
    case let .hostUnreachable(reason):
      "Could not reach the host (\(reason))."
    case let .unexpectedResponse(status):
      "The host answered with HTTP \(status)."
    case .updateRequired:
      WriteGate.refusal
    }
  }
}

/// Abstract client for host `/v1/handoff/{export,import}` endpoints so coordinators and tests can inject fakes.
public nonisolated protocol SessionHandoffClientProtocol: Sendable {
  func exportHandoff(_ request: HandoffExportRequest) async throws(SessionHandoffClientError) -> HandoffExportResponse
  func importHandoff(_ request: HandoffImportRequest) async throws(SessionHandoffClientError) -> HandoffImportResponse
}

/// Authenticated HTTP client for `/v1/handoff/export` and `/v1/handoff/import` on a paired `tamok-host`.
public nonisolated struct SessionHandoffClient: SessionHandoffClientProtocol, Sendable {
  public static let responseByteLimit = SessionHandoffLimits.maxResponseBodyBytes

  public let endpoint: HostEndpoint
  private let token: String
  private let session: URLSession
  private let writeGate: WriteGate?

  public init(
    endpoint: HostEndpoint, token: String, session: URLSession = PrivateURLSession.shared, writeGate: WriteGate? = nil
  ) {
    self.endpoint = endpoint
    self.token = token
    self.session = session
    self.writeGate = writeGate
  }

  public init(
    record: HostRecord, session: URLSession = PrivateURLSession.shared, writeGate: WriteGate? = nil
  ) {
    self.init(endpoint: record.endpoint, token: record.token, session: session, writeGate: writeGate)
  }

  public func exportHandoff(
    _ request: HandoffExportRequest
  ) async throws(SessionHandoffClientError) -> HandoffExportResponse {
    do {
      try SessionHandoffSafety.validateExportRequest(request)
    } catch {
      throw .validationFailed(error.message)
    }
    return try await send(
      path: "v1/handoff/export",
      body: request,
      as: HandoffExportResponse.self,
      timeout: 45
    )
  }

  public func importHandoff(
    _ request: HandoffImportRequest
  ) async throws(SessionHandoffClientError) -> HandoffImportResponse {
    do {
      try SessionHandoffSafety.validateImportRequest(request)
    } catch let validationError {
      switch validationError {
      case .bundleTooLarge, .patchTooLarge, .tooManyUntrackedFiles, .untrackedFileTooLarge:
        throw .payloadTooLarge(validationError.message)
      default:
        throw .validationFailed(validationError.message)
      }
    }
    return try await send(
      path: "v1/handoff/import",
      body: request,
      as: HandoffImportResponse.self,
      timeout: 60
    )
  }

  private func send<Response: Decodable>(
    path: String,
    body: some Encodable,
    as _: Response.Type,
    timeout: TimeInterval
  ) async throws(SessionHandoffClientError) -> Response {
    // A handoff starts work on another machine, so its export is part of a write too.
    if await writeGate?.isClosed == true {
      throw .updateRequired
    }
    var request = URLRequest(url: endpoint.baseURL.appending(path: path), timeoutInterval: timeout)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    do {
      request.httpBody = try WireCoding.wireEncoder().encode(body)
    } catch {
      throw .validationFailed("Could not encode handoff request.")
    }
    let (data, response) = try await boundedData(for: request)
    return try decode(data: data, response: response, as: Response.self)
  }

  private func boundedData(for request: URLRequest) async throws(SessionHandoffClientError) -> (Data, URLResponse) {
    let limit = Self.responseByteLimit
    do {
      let (bytes, response) = try await session.bytes(for: request)
      defer { bytes.task.cancel() }
      if response.expectedContentLength > Int64(limit) {
        throw SessionHandoffClientError.payloadTooLarge("Handoff response exceeds the \(limit)-byte client limit.")
      }
      var data = Data()
      for try await byte in bytes {
        guard data.count < limit else {
          throw SessionHandoffClientError.payloadTooLarge("Handoff response exceeds the \(limit)-byte client limit.")
        }
        data.append(byte)
      }
      return (data, response)
    } catch let error as SessionHandoffClientError {
      throw error
    } catch let error as URLError {
      throw .hostUnreachable(error.code.shortReason)
    } catch {
      throw .hostUnreachable("network error")
    }
  }

  private func decode<Response: Decodable>(
    data: Data,
    response: URLResponse,
    as _: Response.Type
  ) throws(SessionHandoffClientError) -> Response {
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let serverMessage = (try? WireCoding.decoder().decode(ErrorBody.self, from: data))?.message
    switch status {
    case 200 ..< 300:
      guard let decoded = try? WireCoding.decoder().decode(Response.self, from: data) else {
        throw .unexpectedResponse(status)
      }
      return decoded
    case 401:
      throw .unauthorized
    case 403:
      throw .forbidden(serverMessage)
    case 404:
      throw .notFound(serverMessage)
    case 409:
      throw .conflict(serverMessage ?? "Handoff conflicted with destination state and was rolled back.")
    case 413:
      throw .payloadTooLarge(serverMessage ?? "Handoff payload exceeds host size limits.")
    case 400, 422:
      throw .validationFailed(serverMessage ?? "The host rejected this handoff request.")
    default:
      throw .unexpectedResponse(status)
    }
  }

  private struct ErrorBody: Decodable {
    var message: String
  }
}

/// Thread-safe in-memory handoff client for unit tests and previews.
public final nonisolated class InMemorySessionHandoffClient: SessionHandoffClientProtocol, Sendable {
  private struct State {
    var exportResponse: HandoffExportResponse?
    var importResponse: HandoffImportResponse?
    var exportError: SessionHandoffClientError?
    var importError: SessionHandoffClientError?
    var exportedRequests: [HandoffExportRequest] = []
    var importedRequests: [HandoffImportRequest] = []
  }

  private let state: Mutex<State>

  public init(
    exportResponse: HandoffExportResponse? = nil,
    importResponse: HandoffImportResponse? = nil,
    exportError: SessionHandoffClientError? = nil,
    importError: SessionHandoffClientError? = nil
  ) {
    state = Mutex(State(
      exportResponse: exportResponse,
      importResponse: importResponse,
      exportError: exportError,
      importError: importError
    ))
  }

  public var exportedRequests: [HandoffExportRequest] {
    state.withLock { $0.exportedRequests }
  }

  public var importedRequests: [HandoffImportRequest] {
    state.withLock { $0.importedRequests }
  }

  public func setExportError(_ error: SessionHandoffClientError?) {
    state.withLock { $0.exportError = error }
  }

  public func setImportError(_ error: SessionHandoffClientError?) {
    state.withLock { $0.importError = error }
  }

  public func exportHandoff(
    _ request: HandoffExportRequest
  ) async throws(SessionHandoffClientError) -> HandoffExportResponse {
    try state.withLock { state throws(SessionHandoffClientError) in
      state.exportedRequests.append(request)
      if let error = state.exportError {
        throw error
      }
      guard let response = state.exportResponse else {
        throw .notFound("No mock handoff export configured.")
      }
      return response
    }
  }

  public func importHandoff(
    _ request: HandoffImportRequest
  ) async throws(SessionHandoffClientError) -> HandoffImportResponse {
    try state.withLock { state throws(SessionHandoffClientError) in
      state.importedRequests.append(request)
      if let error = state.importError {
        throw error
      }
      if let response = state.importResponse {
        return response
      }
      let branch = request.branchName ?? SessionHandoffSafety.worktreeBranchName(
        sourceBranch: request.handoff.summary.sourceBranch, at: Date()
      )
      let slug = branch.replacingOccurrences(of: "/", with: "-")
      let worktreePath = "\(request.targetRepoPath)-worktrees/\(slug)"
      return HandoffImportResponse(
        repoPath: request.targetRepoPath,
        worktreePath: worktreePath,
        branch: branch,
        headCommit: request.handoff.summary.headCommit,
        appliedCommitCount: request.handoff.summary.unpushedCommitCount,
        appliedPatch: !request.handoff.uncommittedPatch.isEmpty,
        appliedUntrackedCount: request.handoff.untrackedFiles.count,
        handoffNotePath: request.writeHandoffNoteFile ? "\(worktreePath)/HANDOFF.md" : nil,
        readyPromptNote: SessionHandoffSafety.buildReadyPromptNote(
          summary: request.handoff.summary,
          destinationBranch: branch,
          worktreePath: worktreePath,
          note: request.handoff.note
        ),
        importedAt: Date()
      )
    }
  }
}
