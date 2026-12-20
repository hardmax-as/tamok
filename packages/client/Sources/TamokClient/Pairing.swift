import Foundation
import TamokProtocol

/// A host address as the user typed it ("mac.tailnet.ts.net", "https://mac.tailnet.ts.net/"), normalised.
///
/// HTTPS is required, because `tailscale serve` gives the host a real certificate. Plain HTTP is
/// accepted only for loopback hosts (`tamok-host` running locally while developing in the Simulator).
public nonisolated struct HostEndpoint: Codable, Equatable, Hashable, Sendable {
  public let baseURL: URL

  public init(userInput: String) throws(ConnectionError) {
    var text = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !text.contains(" ") else {
      throw .invalidHostURL
    }
    if !text.contains("://") {
      text = "https://" + text
    }
    while text.hasSuffix("/") {
      text.removeLast()
    }
    guard
      var components = URLComponents(string: text),
      let scheme = components.scheme?.lowercased(),
      let host = components.host, !host.isEmpty
    else {
      throw .invalidHostURL
    }
    let loopback = ["localhost", "127.0.0.1", "::1"].contains(host.lowercased())
    guard scheme == "https" || (scheme == "http" && loopback), components.query == nil, components.fragment == nil,
          components.user == nil
    else {
      throw .invalidHostURL
    }
    components.scheme = scheme
    components.host = host.lowercased()
    guard let url = components.url else {
      throw .invalidHostURL
    }
    baseURL = url
  }

  /// `POST /v1/pair`.
  public var pairURL: URL {
    baseURL.appending(path: "v1/pair")
  }

  /// `wss://<host>/v1/ws` (or `ws://` for loopback HTTP).
  public var webSocketURL: URL {
    var components = URLComponents(url: baseURL.appending(path: "v1/ws"), resolvingAgainstBaseURL: false)
    components?.scheme = baseURL.scheme == "http" ? "ws" : "wss"
    return components?.url ?? baseURL
  }

  /// The host name for display ("mac.tailnet.ts.net").
  public var displayName: String {
    baseURL.host() ?? baseURL.absoluteString
  }
}

public nonisolated enum PairingError: Error, Equatable, Sendable {
  case invalidHostURL
  case invalidCode
  /// The host rejected the code (wrong, used or expired).
  case codeRejected
  case hostUnreachable(String)
  case unexpectedResponse(Int)

  public var message: String {
    switch self {
    case .invalidHostURL:
      "Enter the host's HTTPS address, for example https://mac.tailnet.ts.net."
    case .invalidCode:
      "Enter the pairing code that `tamok-host pair` shows on your Mac."
    case .codeRejected:
      "The host did not accept that code. Codes work once and expire; run `tamok-host pair` again."
    case let .hostUnreachable(reason):
      "Could not reach the host (\(reason)). Check that the Mac is awake, on Tailscale, and running tamok-host."
    case let .unexpectedResponse(status):
      "The host answered with HTTP \(status). Check that tamok-host is up to date."
    }
  }
}

/// An in-memory URL session that never follows redirects.
///
/// Pairing posts a one-time code and the device name, so the request must reach the endpoint the user
/// selected and nothing else: a redirect could replay the body to another origin. The session keeps no
/// cache, cookies or credentials on disk.
public nonisolated enum PrivateURLSession {
  /// The shared session for pairing requests.
  public static let shared = make()

  /// A new private session. Tests pass a configuration with in-memory protocol classes.
  public static func make(configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    return URLSession(configuration: configuration, delegate: RedirectRefusal(), delegateQueue: nil)
  }

  private final class RedirectRefusal: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
      newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }
}

/// Exchanges a one-time pairing code for a device token (`POST /v1/pair`).
public nonisolated struct PairingClient: Sendable {
  /// The largest pairing response read from the network. Reading stops at this size.
  static let responseByteLimit = 16 * 1024

  private let session: URLSession

  /// Pass a session only if it also refuses redirects (see ``PrivateURLSession``).
  public init(session: URLSession = PrivateURLSession.shared) {
    self.session = session
  }

  public func pair(
    endpoint: HostEndpoint,
    code: String,
    deviceName: String
  ) async throws(PairingError) -> PairResponse {
    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 128 else {
      throw .invalidCode
    }
    var request = URLRequest(url: endpoint.pairURL, timeoutInterval: 15)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    do {
      request.httpBody = try WireCoding.wireEncoder().encode(PairRequest(code: trimmed, deviceName: deviceName))
    } catch {
      throw .invalidCode
    }
    let (data, response) = try await boundedData(for: request)
    return try Self.decode(data: data, response: response)
  }

  /// Reads at most ``responseByteLimit`` bytes, and only for a success status; a longer body ends the
  /// request at the limit.
  private func boundedData(for request: URLRequest) async throws(PairingError) -> (Data, URLResponse) {
    let limit = Self.responseByteLimit
    do {
      let (bytes, response) = try await session.bytes(for: request)
      defer { bytes.task.cancel() }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard (200 ..< 300).contains(status) else {
        return (Data(), response)
      }
      guard response.expectedContentLength <= Int64(limit) else {
        throw PairingError.unexpectedResponse(status)
      }
      var data = Data()
      data.reserveCapacity(limit)
      for try await byte in bytes {
        guard data.count < limit else {
          throw PairingError.unexpectedResponse(status)
        }
        data.append(byte)
      }
      return (data, response)
    } catch let error as PairingError {
      throw error
    } catch let error as URLError {
      throw .hostUnreachable(error.code.shortReason)
    } catch {
      throw .hostUnreachable("network error")
    }
  }

  static func decode(data: Data, response: URLResponse) throws(PairingError) -> PairResponse {
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    switch status {
    case 200 ..< 300:
      guard data.count <= responseByteLimit, let reply = try? WireCoding.decoder().decode(
              PairResponse.self,
              from: data
            ),
            !reply.token.isEmpty, !reply.deviceId.isEmpty
      else {
        throw .unexpectedResponse(status)
      }
      return reply
    case 400, 401, 403, 404, 410:
      throw .codeRejected
    default:
      throw .unexpectedResponse(status)
    }
  }
}

nonisolated extension URLError.Code {
  /// A short, user-facing cause. Never includes the URL.
  var shortReason: String {
    switch self {
    case .notConnectedToInternet: "offline"
    case .cannotFindHost, .dnsLookupFailed: "host name not found"
    case .cannotConnectToHost: "connection refused"
    case .timedOut: "timed out"
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
      "TLS failed"
    case .appTransportSecurityRequiresSecureConnection: "HTTPS required"
    default: "error \(rawValue)"
    }
  }
}
