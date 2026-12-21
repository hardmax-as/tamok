import Foundation
import Synchronization
import TamokProtocol

/// Errors returned by `AutomationsClient` (`TAM-249`).
public nonisolated enum AutomationsClientError: Error, Equatable, Sendable {
  case unauthorized
  case forbidden
  case notFound
  case validationFailed(String)
  case hostUnreachable(String)
  case unexpectedResponse(Int)
  /// The app must be updated before it writes again (`WriteGate`). Nothing was sent.
  case updateRequired

  public var message: String {
    switch self {
    case .unauthorized:
      "This device's pairing token was rejected. Pair with the Mac again."
    case .forbidden:
      "The host refused this request. Check Tailscale identity and host access."
    case .notFound:
      "That automation rule no longer exists on this host."
    case let .validationFailed(detail):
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

/// Abstract client for host `/v1/automations` endpoints so views and tests can inject fakes.
public nonisolated protocol AutomationsClientProtocol: Sendable {
  func list() async throws(AutomationsClientError) -> AutomationsSnapshot
  func save(_ rule: AutomationRule) async throws(AutomationsClientError) -> AutomationRuleUpsertResponse
  func delete(id: String) async throws(AutomationsClientError) -> AutomationDeleteResponse
  func toggle(id: String, enabled: Bool) async throws(AutomationsClientError) -> AutomationRuleUpsertResponse
  func runNow(id: String) async throws(AutomationsClientError) -> AutomationRunResponse
}

/// Authenticated HTTP client for `/v1/automations` on a paired `tamok-host` (`TAM-249`).
public nonisolated struct AutomationsClient: AutomationsClientProtocol, Sendable {
  public static let responseByteLimit = 512 * 1024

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

  public func list() async throws(AutomationsClientError) -> AutomationsSnapshot {
    try await send(method: "GET", path: "v1/automations", body: Int?.none, as: AutomationsSnapshot.self)
  }

  public func save(_ rule: AutomationRule) async throws(AutomationsClientError) -> AutomationRuleUpsertResponse {
    do {
      _ = try AutomationSafety.validatedRule(rule)
    } catch {
      throw .validationFailed(error.message)
    }
    return try await send(
      method: "POST", path: "v1/automations", body: rule, as: AutomationRuleUpsertResponse.self
    )
  }

  public func delete(id: String) async throws(AutomationsClientError) -> AutomationDeleteResponse {
    let encoded = try encodeRuleID(id)
    return try await send(
      method: "DELETE", path: "v1/automations/\(encoded)", body: Int?.none, as: AutomationDeleteResponse.self
    )
  }

  public func toggle(id: String, enabled: Bool) async throws(AutomationsClientError) -> AutomationRuleUpsertResponse {
    let encoded = try encodeRuleID(id)
    return try await send(
      method: "POST",
      path: "v1/automations/\(encoded)/toggle",
      body: AutomationToggleRequest(enabled: enabled),
      as: AutomationRuleUpsertResponse.self
    )
  }

  public func runNow(id: String) async throws(AutomationsClientError) -> AutomationRunResponse {
    let encoded = try encodeRuleID(id)
    return try await send(
      method: "POST",
      path: "v1/automations/\(encoded)/run",
      body: Int?.none,
      as: AutomationRunResponse.self,
      timeout: 30
    )
  }

  private func encodeRuleID(_ id: String) throws(AutomationsClientError) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
    guard !id.isEmpty, id.count <= AutomationLimits.maxRuleIDCharacters,
          let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed)
    else { throw .validationFailed("Invalid automation rule ID.") }
    return encoded
  }

  private func send<Response: Decodable>(
    method: String,
    path: String,
    body: (some Encodable)?,
    as _: Response.Type,
    timeout: TimeInterval = 15
  ) async throws(AutomationsClientError) -> Response {
    if method != "GET", await writeGate?.isClosed == true {
      throw .updateRequired
    }
    var request = URLRequest(url: endpoint.baseURL.appending(path: path), timeoutInterval: timeout)
    request.httpMethod = method
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      do {
        request.httpBody = try WireCoding.wireEncoder().encode(body)
      } catch {
        throw .validationFailed("Could not encode automation request.")
      }
    }
    let (data, response) = try await boundedData(for: request)
    return try decode(data: data, response: response, as: Response.self)
  }

  private func boundedData(for request: URLRequest) async throws(AutomationsClientError) -> (Data, URLResponse) {
    let limit = Self.responseByteLimit
    do {
      let (bytes, response) = try await session.bytes(for: request)
      defer { bytes.task.cancel() }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      if response.expectedContentLength > Int64(limit) {
        throw AutomationsClientError.unexpectedResponse(status)
      }
      var data = Data()
      for try await byte in bytes {
        guard data.count < limit else {
          throw AutomationsClientError.unexpectedResponse(status)
        }
        data.append(byte)
      }
      return (data, response)
    } catch let error as AutomationsClientError {
      throw error
    } catch let error as URLError {
      throw .hostUnreachable(error.code.shortReason)
    } catch {
      throw .hostUnreachable("network error")
    }
  }

  private func decode<Response: Decodable>(
    data: Data, response: URLResponse, as _: Response.Type
  ) throws(AutomationsClientError) -> Response {
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    switch status {
    case 200 ..< 300:
      guard let decoded = try? WireCoding.decoder().decode(Response.self, from: data) else {
        throw .unexpectedResponse(status)
      }
      return decoded
    case 401:
      throw .unauthorized
    case 403:
      throw .forbidden
    case 404:
      throw .notFound
    case 400, 422:
      let detail = (try? WireCoding.decoder().decode(ErrorBody.self, from: data))?.message
        ?? "The host rejected this automation request."
      throw .validationFailed(detail)
    default:
      throw .unexpectedResponse(status)
    }
  }

  private struct ErrorBody: Decodable {
    var message: String
  }
}

/// Thread-safe in-memory automations client for demo hosts and unit tests (`TAM-249`).
public final nonisolated class InMemoryAutomationsClient: AutomationsClientProtocol, Sendable {
  private struct State {
    var snapshot: AutomationsSnapshot
    var failNext: AutomationsClientError?
  }

  private let state: Mutex<State>

  public init(snapshot: AutomationsSnapshot = AutomationsSnapshot()) {
    state = Mutex(State(snapshot: snapshot))
  }

  public func setFailure(_ error: AutomationsClientError?) {
    state.withLock { $0.failNext = error }
  }

  public func list() async throws(AutomationsClientError) -> AutomationsSnapshot {
    try checkFailure()
    return state.withLock { $0.snapshot }
  }

  public func save(_ rule: AutomationRule) async throws(AutomationsClientError) -> AutomationRuleUpsertResponse {
    try checkFailure()
    let clean: AutomationRule
    do {
      clean = try AutomationSafety.validatedRule(rule)
    } catch {
      throw .validationFailed(error.message)
    }
    return try state.withLock { state throws(AutomationsClientError) in
      if let index = state.snapshot.rules.firstIndex(where: { $0.id == clean.id }) {
        state.snapshot.rules[index] = clean
      } else {
        guard state.snapshot.rules.count < AutomationLimits.maxRules else {
          throw .validationFailed(AutomationValidationError.tooManyRules.message)
        }
        state.snapshot.rules.append(clean)
      }
      return AutomationRuleUpsertResponse(rule: clean, snapshot: state.snapshot)
    }
  }

  public func delete(id: String) async throws(AutomationsClientError) -> AutomationDeleteResponse {
    try checkFailure()
    return try state.withLock { state throws(AutomationsClientError) in
      guard let index = state.snapshot.rules.firstIndex(where: { $0.id == id }) else {
        throw .notFound
      }
      state.snapshot.rules.remove(at: index)
      return AutomationDeleteResponse(deletedId: id, snapshot: state.snapshot)
    }
  }

  public func toggle(id: String, enabled: Bool) async throws(AutomationsClientError) -> AutomationRuleUpsertResponse {
    try checkFailure()
    return try state.withLock { state throws(AutomationsClientError) in
      guard let index = state.snapshot.rules.firstIndex(where: { $0.id == id }) else {
        throw .notFound
      }
      state.snapshot.rules[index].enabled = enabled
      let rule = state.snapshot.rules[index]
      return AutomationRuleUpsertResponse(rule: rule, snapshot: state.snapshot)
    }
  }

  public func runNow(id: String) async throws(AutomationsClientError) -> AutomationRunResponse {
    try checkFailure()
    return try state.withLock { state throws(AutomationsClientError) in
      guard let rule = state.snapshot.rules.first(where: { $0.id == id }) else {
        throw .notFound
      }
      let now = Date()
      let paused = (state.snapshot.weeklyPercentUsed ?? 0) >= Double(rule.weeklyQuotaPausePercent)
      let branch = paused ? nil : AutomationSafety.worktreeBranchName(for: rule, at: now, suffix: "demo")
      let record = AutomationRunRecord(
        id: UUID().uuidString.lowercased(),
        ruleId: rule.id,
        startedAt: now,
        outcome: paused ? .pausedQuotaGuard : .started,
        sessionId: paused ? nil : "demo:auto-\(rule.id)",
        worktreeBranch: branch,
        summary: paused
          ? "Paused by quota guard (limit \(rule.weeklyQuotaPausePercent)%)."
          : "Started isolated session on \(branch ?? "auto/demo")."
      )
      state.snapshot.recentRuns.insert(record, at: 0)
      return AutomationRunResponse(record: record, snapshot: state.snapshot)
    }
  }

  private func checkFailure() throws(AutomationsClientError) {
    if let error = state.withLock({ state -> AutomationsClientError? in
      let next = state.failNext
      state.failNext = nil
      return next
    }) {
      throw error
    }
  }
}
