import Foundation
import TamokProtocol

// MARK: - The phone's side of the push relay (TAM-147, docs/PUSH-RELAY.md)

/// Resolves what a connection gives its host for the host's push route: the relay registration in relay mode,
/// nil otherwise. Called on every connect and when the APNs token changes. The app implements it with
/// `PushRelayRegistrar` and the Keychain.
public typealias PushRouteHandler =
  @Sendable (_ route: PushRoute, _ token: String, _ environment: PushEnvironment) async -> PushRelayRegistration?

/// One host's registration at the relay, as the phone keeps it inside that host's `HostRecord` (Keychain). The owner
/// key refreshes and deletes it; the host gets only `forHost` (handle and send key), never the APNs token.
public nonisolated struct PhoneRelayRegistration: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
  public var relay: String
  public var handle: String
  public var ownerKey: String
  public var sendKey: String
  /// The APNs token and environment the relay holds for this handle.
  public var token: String
  public var environment: PushEnvironment
  public var refreshedAt: Date

  public init(
    relay: String,
    handle: String,
    ownerKey: String,
    sendKey: String,
    token: String,
    environment: PushEnvironment,
    refreshedAt: Date
  ) {
    self.relay = relay
    self.handle = handle
    self.ownerKey = ownerKey
    self.sendKey = sendKey
    self.token = token
    self.environment = environment
    self.refreshedAt = refreshedAt
  }

  public var forHost: PushRelayRegistration {
    PushRelayRegistration(relay: relay, handle: handle, sendKey: sendKey, environment: environment)
  }

  /// Never prints a key or the token.
  public var description: String {
    "PhoneRelayRegistration(relay: \(relay), handle: \(handle), environment: \(environment.rawValue))"
  }
}

/// One HTTP exchange with the relay. The real one is `URLSessionPushRelayHTTP`; tests use a fake relay.
public nonisolated protocol PushRelayHTTP: Sendable {
  func send(_ request: URLRequest) async throws -> (status: Int, body: Data)
}

/// URLSession without cookies or cache, 15 s per request, at most 4 KB of an answer.
public nonisolated struct URLSessionPushRelayHTTP: PushRelayHTTP {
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

/// The relay's three phone calls: register, refresh with the owner key, unregister with the owner key.
public nonisolated struct PushRelayClient: Sendable {
  public enum Refresh: Equatable, Sendable {
    case refreshed
    /// The relay no longer has it (deleted, expired, or its keys were rotated): register again.
    case gone
    /// No answer, or an answer that says nothing about the registration.
    case failed
  }

  private let http: any PushRelayHTTP
  private let now: @Sendable () -> Date

  public init(http: any PushRelayHTTP = URLSessionPushRelayHTTP(), now: @escaping @Sendable () -> Date = { Date() }) {
    self.http = http
    self.now = now
  }

  /// A new registration, or nil when the relay did not create one.
  public func register(relay: String, token: String, environment: PushEnvironment) async -> PhoneRelayRegistration? {
    guard let body = try? JSONEncoder().encode(TokenBody(token: token, environment: environment)),
          let answer = await send(relay: relay, method: "POST", path: "/v1/registrations", body: body, key: nil),
          answer.status == 201,
          let created = try? JSONDecoder().decode(Created.self, from: answer.body)
    else { return nil }
    let registration = PhoneRelayRegistration(
      relay: relay, handle: created.handle, ownerKey: created.ownerKey, sendKey: created.sendKey, token: token,
      environment: environment, refreshedAt: now()
    )
    let valid = registration.forHost.isValid && PushRelaySignature.keyData(registration.ownerKey) != nil
    return valid ? registration : nil
  }

  public func refresh(_ registration: PhoneRelayRegistration, token: String, environment: PushEnvironment) async
    -> Refresh
  {
    guard let body = try? JSONEncoder().encode(TokenBody(token: token, environment: environment)),
          let answer = await send(
            relay: registration.relay, method: "PUT", path: "/v1/registrations/\(registration.handle)", body: body,
            key: registration.ownerKey
          )
    else { return .failed }
    switch (answer.status, PushRelayError.code(in: answer.body)) {
    case (200, _): return .refreshed
    case (404, _), (401, "unauthorized"): return .gone
    default: return .failed
    }
  }

  /// Best effort: true when the relay confirmed it.
  @discardableResult
  public func unregister(_ registration: PhoneRelayRegistration) async -> Bool {
    let answer = await send(
      relay: registration.relay, method: "DELETE", path: "/v1/registrations/\(registration.handle)", body: Data(),
      key: registration.ownerKey
    )
    return answer?.status == 200
  }

  private struct TokenBody: Encodable {
    var token: String
    var environment: PushEnvironment
  }

  private struct Created: Decodable {
    var handle: String
    var ownerKey: String
    var sendKey: String
  }

  private func send(relay: String, method: String, path: String, body: Data, key: String?) async
    -> (status: Int, body: Data)?
  {
    guard let url = URL(string: relay + path) else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = method
    if let key {
      let signed = PushRelaySignature.Request(
        method: method, path: path, body: body, time: Int(now().timeIntervalSince1970)
      )
      guard let headers = PushRelaySignature.headers(for: signed, key: key, scope: .owner) else { return nil }
      for (name, value) in headers {
        request.setValue(value, forHTTPHeaderField: name)
      }
    }
    if !body.isEmpty {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "content-type")
    }
    return try? await http.send(request)
  }
}

/// Decides, per host and connect, what the phone does at the relay and what it gives the host:
/// - a direct host: deletes any relay registration kept for it and gives nothing (the token goes directly);
/// - a relay host: registers once, refreshes when the token changed, when the host says it holds none, or weekly
///   (which also keeps the relay's 60-day expiry away), and registers again when the relay lost it.
/// It registers only with a relay Hardmax runs (`PushRelayOrigin.known`), whatever a host names.
public nonisolated struct PushRelayRegistrar: Sendable {
  public static let refreshInterval: TimeInterval = 7 * 24 * 60 * 60

  public struct Resolution: Equatable, Sendable {
    /// What the phone keeps for this host from now on.
    public var stored: PhoneRelayRegistration?
    /// What the phone sends the host now; nil sends nothing.
    public var forHost: PushRelayRegistration?
    /// `stored` differs from what was kept, so the app saves it.
    public var changed: Bool
  }

  private let client: PushRelayClient
  private let trusted: Set<String>
  private let now: @Sendable () -> Date

  public init(
    client: PushRelayClient = PushRelayClient(),
    trusted: Set<String> = PushRelayOrigin.known,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.client = client
    self.trusted = trusted
    self.now = now
  }

  public func resolve(
    route: PushRoute,
    token: String,
    environment: PushEnvironment,
    stored: PhoneRelayRegistration?
  ) async -> Resolution {
    guard route.mode == .relay else {
      if let stored {
        await client.unregister(stored)
      }
      return Resolution(stored: nil, forHost: nil, changed: stored != nil)
    }
    guard let origin = route.relay.flatMap(PushRelayOrigin.normalized), trusted.contains(origin) else {
      return Resolution(stored: stored, forHost: nil, changed: false)
    }
    var kept = stored
    if let current = kept, current.relay != origin {
      await client.unregister(current)
      kept = nil
    }
    if let current = kept {
      let unchanged = current.token == token && current.environment == environment
      if unchanged, route.registered, now().timeIntervalSince(current.refreshedAt) < Self.refreshInterval {
        return Resolution(stored: current, forHost: current.forHost, changed: kept != stored)
      }
      switch await client.refresh(current, token: token, environment: environment) {
      case .refreshed:
        var refreshed = current
        refreshed.token = token
        refreshed.environment = environment
        refreshed.refreshedAt = now()
        return Resolution(stored: refreshed, forHost: refreshed.forHost, changed: true)
      case .failed:
        // Offline: the host may still hold a working registration; only a stale token must not go out.
        return Resolution(stored: current, forHost: unchanged ? current.forHost : nil, changed: kept != stored)
      case .gone:
        kept = nil
      }
    }
    let created = await client.register(relay: origin, token: token, environment: environment)
    return Resolution(stored: created, forHost: created?.forHost, changed: created != stored)
  }

  /// Deletes a registration at the relay (the host was removed from the phone). Best effort.
  public func unregister(_ stored: PhoneRelayRegistration) async {
    await client.unregister(stored)
  }
}
