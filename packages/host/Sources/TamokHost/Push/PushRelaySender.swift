import Foundation
import TamokProtocol
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// One HTTP exchange with the push relay. The real one is `URLSessionRelayTransport`; tests use a fake relay.
public protocol RelayTransport: Sendable {
  func send(_ request: URLRequest) async throws -> (status: Int, body: Data)
}

/// URLSession without cookies or cache, 15 s per request. Reads at most 4 KB of an answer.
public struct URLSessionRelayTransport: RelayTransport {
  private let session: URLSession

  public init() {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    session = URLSession(configuration: configuration)
  }

  public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
    let (data, response) = try await session.data(for: request)
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, data.prefix(4096))
  }
}

/// Sends pushes through the Hardmax push relay (TAM-147, docs/PUSH-RELAY.md) with a device's relay registration,
/// so this host never holds the APNs token or key. Every request is signed with the registration's send key and
/// carries this host's random install id (`tamok-relay-host`) for the relay's per-host limit.
///
/// It logs nothing; callers log the coarse result (`APNsDelivery.summary`) only.
public struct PushRelaySender: Sendable {
  public let origin: String
  public let hostID: String
  private let transport: any RelayTransport
  private let now: @Sendable () -> Date

  public init(
    origin: String,
    hostID: String,
    transport: any RelayTransport = URLSessionRelayTransport(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.origin = origin
    self.hostID = hostID
    self.transport = transport
    self.now = now
  }

  /// Sends one relay push body (`PushMessage.relayBody`). Never throws.
  /// - `delivered` on 200;
  /// - `tokenRejected` when the registration is gone or no longer accepted (404, 410, 401 `unauthorized`): the
  ///   caller drops it and the phone registers again on its next connect;
  /// - `failed` otherwise, with the status and the relay's error code (`clock-skew`, `rate-limited`, ...).
  public func push(_ body: Data, with registration: PushRelayRegistration) async -> APNsDelivery {
    guard registration.relay == origin else { return .failed(status: nil, reason: "other-relay") }
    let path = "/v1/registrations/\(registration.handle)/push"
    guard let answer = await send("POST", path: path, body: body, key: registration.sendKey) else {
      return .failed(status: nil, reason: nil)
    }
    let code = PushRelayError.code(in: answer.body)
    switch (answer.status, code) {
    case (200, _):
      return .delivered
    case (404, _), (410, _), (401, "unauthorized"):
      return .tokenRejected(status: answer.status)
    default:
      return .failed(status: answer.status, reason: code)
    }
  }

  /// Deletes the registration at the relay (device revoked). Best effort: true when the relay confirmed it.
  @discardableResult
  public func unregister(_ registration: PushRelayRegistration) async -> Bool {
    guard registration.relay == origin else { return false }
    let answer = await send(
      "DELETE",
      path: "/v1/registrations/\(registration.handle)",
      body: Data(),
      key: registration.sendKey
    )
    return answer?.status == 200
  }

  private func send(_ method: String, path: String, body: Data, key: String) async -> (status: Int, body: Data)? {
    let signed = PushRelaySignature.Request(
      method: method, path: path, body: body, host: hostID, time: Int(now().timeIntervalSince1970)
    )
    guard let headers = PushRelaySignature.headers(for: signed, key: key, scope: .send),
          let url = URL(string: origin + path) else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = method
    for (name, value) in headers {
      request.setValue(value, forHTTPHeaderField: name)
    }
    if !body.isEmpty {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "content-type")
    }
    return try? await transport.send(request)
  }
}

/// This host's random relay install id, kept in `push-relay-host-id` in the data directory (mode 0600), so the
/// relay can limit pushes per host without knowing which host it is.
public enum PushRelayHostID {
  static let fileName = "push-relay-host-id"

  public static func load(directory: URL) throws -> String {
    let url = directory.appending(path: fileName)
    if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8),
       PushRelaySignature.isHostID(text.trimmingCharacters(in: .whitespacesAndNewlines))
    {
      return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let id = PushRelaySignature.newHostID()
    try SecureFile.ensureDirectory(directory)
    try SecureFile.write(Data(id.utf8), to: url)
    return id
  }
}
