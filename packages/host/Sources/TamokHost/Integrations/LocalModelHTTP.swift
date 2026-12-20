import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Each production request is a GET to one of these literal loopback endpoints.
enum LocalModelEndpoint: CaseIterable, Sendable {
  case running, installed, studio, studioDetails, mlx, llamaCpp

  var port: Int {
    switch self {
    case .running, .installed: 11434
    case .studio, .studioDetails: 1234
    case .mlx: 8080
    case .llamaCpp: 8081
    }
  }

  var path: String {
    switch self {
    case .running: "/api/ps"
    case .installed: "/api/tags"
    case .studio, .mlx, .llamaCpp: "/v1/models"
    case .studioDetails: "/api/v1/models"
    }
  }
}

struct LocalModelHTTP: Sendable {
  static let maxBytes = 256 * 1024
  #if canImport(FoundationNetworking)
    private let timeout: TimeInterval
  #else
    private let session: URLSession
  #endif

  init(timeout: TimeInterval = 2) {
    #if canImport(FoundationNetworking)
      self.timeout = timeout
    #else
      session = URLSession(configuration: Self.makeConfiguration(timeout: timeout))
    #endif
  }

  private static func makeConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = timeout
    config.connectionProxyDictionary = [
      "HTTPEnable": 0,
      "HTTPSEnable": 0,
      "SOCKSEnable": 0,
      "ProxyAutoConfigEnable": 0,
      "ProxyAutoDiscoveryEnable": 0,
    ]
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    return config
  }

  func get(_ endpoint: LocalModelEndpoint, port: Int? = nil) async throws -> Data {
    guard let url = URL(string: "http://127.0.0.1:\(port ?? endpoint.port)\(endpoint.path)") else {
      throw URLError(.badURL)
    }
    var request = URLRequest(url: url)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    #if canImport(FoundationNetworking)
      let linuxSession = URLSession(
        configuration: Self.makeConfiguration(timeout: timeout),
        delegate: LocalOnlyDelegate(),
        delegateQueue: nil
      )
      defer { linuxSession.finishTasksAndInvalidate() }
      let (data, response) = try await linuxSession.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200,
            response.expectedContentLength <= Self.maxBytes else { throw URLError(.badServerResponse) }
      guard data.count <= Self.maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
      return data
    #else
      let (bytes, response) = try await session.bytes(for: request, delegate: LocalOnlyDelegate())
      defer { bytes.task.cancel() }
      guard (response as? HTTPURLResponse)?.statusCode == 200,
            response.expectedContentLength <= Self.maxBytes else { throw URLError(.badServerResponse) }
      var data = Data()
      for try await byte in bytes {
        guard data.count < Self.maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
        data.append(byte)
      }
      return data
    #endif
  }

  private final class LocalOnlyDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _: URLSession,
      task _: URLSessionTask,
      willPerformHTTPRedirection _: HTTPURLResponse,
      newRequest _: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }

    func urlSession(
      _: URLSession,
      task _: URLSessionTask,
      didReceive _: URLAuthenticationChallenge,
      completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?)
        -> Void
    ) {
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }
}
