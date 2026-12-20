import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Plain HTTP to 127.0.0.1 through an ephemeral URLSession: no cookies, no cache, short timeouts, and a
/// body cap enforced while streaming.
public struct URLSessionNjunisTransport: NjunisTransport {
  private let live: URLSession
  private let planUsage: URLSession
  private let history: URLSession
  #if canImport(FoundationNetworking)
    private let liveTimeout: Duration
    private let planUsageTimeout: Duration
    private let historyTimeout: Duration
  #endif

  public init(timeout: Duration = .seconds(3), planUsageTimeout: Duration = .seconds(20)) {
    live = Self.session(timeout: timeout)
    history = Self.session(timeout: .seconds(20))
    planUsage = Self.session(timeout: planUsageTimeout, resourceMultiplier: 1)
    #if canImport(FoundationNetworking)
      liveTimeout = timeout
      self.planUsageTimeout = planUsageTimeout
      historyTimeout = .seconds(20)
    #endif
  }

  private static func session(timeout: Duration, resourceMultiplier: Double = 2) -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    let raw = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
    #if canImport(FoundationNetworking)
      // libcurl truncates sub-second URLSession timeouts to 0; enforce exact sub-second deadlines in Swift below.
      let seconds = max(1.0, raw.rounded(.up))
    #else
      let seconds = raw
    #endif
    configuration.timeoutIntervalForRequest = seconds
    configuration.timeoutIntervalForResource = seconds * resourceMultiplier
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.connectionProxyDictionary = [:]
    return URLSession(configuration: configuration)
  }

  public func get(
    _ url: URL,
    bearer: String?,
    maxBytes: Int,
    window: NjunisReadWindow
  ) async throws(NjunisError) -> (status: Int, body: Data) {
    var request = URLRequest(url: url)
    if let bearer {
      request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
    }
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let session = switch window {
    case .live: live
    case .history: history
    case .planUsage: planUsage
    }
    #if canImport(FoundationNetworking)
      return try await fetchLinux(request: request, session: session, maxBytes: maxBytes, window: window)
    #else
      return try await fetchApple(request: request, session: session, maxBytes: maxBytes)
    #endif
  }

  #if canImport(FoundationNetworking)
    private func fetchLinux(
      request: URLRequest,
      session: URLSession,
      maxBytes: Int,
      window: NjunisReadWindow
    ) async throws(NjunisError) -> (status: Int, body: Data) {
      let deadline = switch window {
      case .live: liveTimeout
      case .history: historyTimeout
      case .planUsage: planUsageTimeout
      }
      let data: Data
      let response: URLResponse
      do {
        (data, response) = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
          group.addTask { try await session.data(for: request) }
          group.addTask {
            try await Task.sleep(for: deadline)
            throw URLError(.timedOut)
          }
          defer { group.cancelAll() }
          guard let first = try await group.next() else { throw URLError(.unknown) }
          return first
        }
      } catch {
        throw .unreachable
      }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      if response.expectedContentLength > Int64(maxBytes) || data.count > maxBytes {
        throw .tooLarge
      }
      return (status, data)
    }
  #else
    private func fetchApple(
      request: URLRequest,
      session: URLSession,
      maxBytes: Int
    ) async throws(NjunisError) -> (status: Int, body: Data) {
      let bytes: URLSession.AsyncBytes
      let response: URLResponse
      do {
        (bytes, response) = try await session.bytes(for: request)
      } catch {
        throw .unreachable
      }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      if response.expectedContentLength > Int64(maxBytes) {
        throw .tooLarge
      }
      var body = Data()
      do {
        for try await byte in bytes {
          body.append(byte)
          if body.count > maxBytes {
            throw NjunisError.tooLarge
          }
        }
      } catch NjunisError.tooLarge {
        throw .tooLarge
      } catch {
        throw .unreachable
      }
      return (status, body)
    }
  #endif
}
