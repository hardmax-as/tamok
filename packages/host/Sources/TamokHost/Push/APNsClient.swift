#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// One request to APNs, already fully built (URL, headers, body).
public struct APNsRequest: Sendable, Equatable {
  public var url: URL
  public var headers: [String: String]
  public var body: Data
}

/// APNs' answer: the HTTP status and, on errors, Apple's `reason` code (`BadDeviceToken`, ...).
public struct APNsResponse: Sendable, Equatable {
  public var status: Int
  public var reason: String?

  public init(status: Int, reason: String? = nil) {
    self.status = status
    self.reason = reason
  }
}

/// Sends one request to APNs. The real one is `URLSessionPushTransport`; tests use a fake.
public protocol PushTransport: Sendable {
  func send(_ request: APNsRequest) async throws -> APNsResponse
}

/// HTTP/2 POST through URLSession, which negotiates `h2` with APNs over ALPN and keeps the connection
/// open between requests (docs/versions/2026-11-27-apns-urlsession-http2.md). One session per host
/// process; APNs wants long-lived connections rather than one per push.
public struct URLSessionPushTransport: PushTransport {
  private let session: URLSession

  public init() {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    session = URLSession(configuration: configuration)
  }

  public func send(_ request: APNsRequest) async throws -> APNsResponse {
    var urlRequest = URLRequest(url: request.url)
    urlRequest.httpMethod = "POST"
    for (name, value) in request.headers {
      urlRequest.setValue(value, forHTTPHeaderField: name)
    }
    urlRequest.httpBody = request.body
    let (data, response) = try await session.data(for: urlRequest)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    return APNsResponse(status: status, reason: APNsClient.reason(from: data))
  }
}

/// What happened to one push.
public enum APNsDelivery: Equatable, Sendable {
  case delivered
  /// APNs says the token is dead (410 `Unregistered`, 400 `BadDeviceToken`): stop using it.
  case tokenRejected(status: Int)
  case failed(status: Int?, reason: String?)
  /// No key for this token's environment was loaded.
  case noCredentials

  /// For logs and `push-test`: the HTTP status and Apple's reason code, nothing else.
  public var summary: String {
    switch self {
    case .delivered: "200"
    case let .tokenRejected(status): "\(status) (token dropped)"
    case let .failed(status, reason): [status.map(String.init) ?? "no response", reason].compactMap(\.self)
      .joined(separator: " ")
    case .noCredentials: "skipped (no APNs key for this environment)"
    }
  }
}

/// Builds and sends APNs alert requests with token auth, one signer per environment (sandbox and
/// production keys are separate, docs/STACK.md "Push").
public struct APNsClient: Sendable {
  public static let sandboxHost = "https://api.sandbox.push.apple.com"
  public static let productionHost = "https://api.push.apple.com"
  /// An undelivered "needs you" is useless after an hour; APNs stores it at most that long.
  public static let expiration: TimeInterval = 60 * 60
  static let maxCollapseIDBytes = 64

  public let topic: String
  private let transport: any PushTransport
  private let signers: [PushEnvironment: APNsTokenSigner]
  private let now: @Sendable () -> Date

  public init(
    topic: String,
    transport: any PushTransport,
    signers: [PushEnvironment: APNsTokenSigner],
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.topic = topic
    self.transport = transport
    self.signers = signers
    self.now = now
  }

  public var environments: Set<PushEnvironment> {
    Set(signers.keys)
  }

  /// Sends `payload` to one device token. Never throws; network errors become `.failed(nil, nil)`.
  public func send(
    payload: Data,
    deviceToken: String,
    environment: PushEnvironment,
    collapseID: String?,
    liveActivity: Bool = false,
    priority: String = "10",
    pushType: String = "alert"
  ) async -> APNsDelivery {
    guard let signer = signers[environment] else { return .noCredentials }
    guard PushTokens.isValid(deviceToken), payload.count <= PushPayload.maxBytes else {
      return .failed(status: nil, reason: "invalid request")
    }
    let jwt: String
    do { jwt = try await signer.token() } catch { return .failed(status: nil, reason: "signing failed") }
    let request = makeRequest(
      payload: payload,
      deviceToken: deviceToken,
      environment: environment,
      collapseID: collapseID,
      jwt: jwt, liveActivity: liveActivity, priority: priority, pushType: pushType
    )
    let response: APNsResponse
    do { response = try await transport.send(request) } catch { return .failed(status: nil, reason: nil) }
    switch (response.status, response.reason) {
    case (200, _):
      return .delivered
    case (410, _), (400, "BadDeviceToken"):
      return .tokenRejected(status: response.status)
    case (403, "ExpiredProviderToken"), (403, "InvalidProviderToken"):
      await signer.invalidate()
      return .failed(status: response.status, reason: response.reason)
    default:
      return .failed(status: response.status, reason: response.reason)
    }
  }

  func makeRequest(
    payload: Data,
    deviceToken: String,
    environment: PushEnvironment,
    collapseID: String?,
    jwt: String, liveActivity: Bool = false, priority: String = "10", pushType: String = "alert"
  ) -> APNsRequest {
    let host = environment == .production ? Self.productionHost : Self.sandboxHost
    // The token is validated hex, so the URL always parses.
    let url = URL(string: host + "/3/device/" + deviceToken) ?? URL(fileURLWithPath: "/")
    var headers = [
      "authorization": "bearer " + jwt,
      "apns-topic": liveActivity ? topic + ".push-type.liveactivity" : topic,
      "apns-push-type": liveActivity ? "liveactivity" : Self.pushType(pushType),
      // Apple requires priority 5 for background pushes; 10 would be rejected.
      "apns-priority": liveActivity || pushType == "background" ? "5" : priority,
      "apns-expiration": String(Int(now().timeIntervalSince1970 + Self.expiration)),
    ]
    if let collapseID {
      headers["apns-collapse-id"] = Self.collapseID(collapseID)
    }
    return APNsRequest(url: url, headers: headers, body: payload)
  }

  /// Only the two push types the host sends to the app itself; anything else falls back to an alert.
  static func pushType(_ requested: String) -> String {
    requested == "background" ? "background" : "alert"
  }

  /// `apns-collapse-id` (≤ 64 bytes, visible to Apple) is always the opaque `PushReference`, never the
  /// raw session id.
  static func collapseID(_ sessionID: String) -> String {
    PushReference.forSession(sessionID)
  }

  /// Apple's `reason` code from an error body, kept only if it looks like one (a short identifier), so
  /// nothing else from the response ever reaches a log.
  static func reason(from data: Data) -> String? {
    guard !data.isEmpty, data.count <= 4096,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let reason = object["reason"] as? String,
          (1 ... 64).contains(reason.count),
          reason.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isAlphabetic })
    else { return nil }
    return reason
  }
}

/// APNs device tokens as the app sends them: hex, 64 characters today, longer allowed.
public enum PushTokens {
  public static let maxLength = 200

  public static func isValid(_ token: String) -> Bool {
    (16 ... maxLength).contains(token.utf8.count) && token.utf8.count.isMultiple(of: 2)
      && token.unicodeScalars.allSatisfy(\.properties.isASCIIHexDigit)
  }

  /// Lowercased, so the same token from two registrations compares equal.
  public static func normalized(_ token: String) -> String? {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return isValid(trimmed) ? trimmed : nil
  }
}
