import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// Pairing over an in-memory URL loader: redirects are refused and the response is read under a byte limit.
@Suite(.timeLimit(.minutes(5)))
struct PairingNetworkTests {
  func session(followingRedirects: Bool = false) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FakePairingHost.self]
    return followingRedirects ? URLSession(configuration: config) : PrivateURLSession.make(configuration: config)
  }

  @Test func pairsThroughThePrivateSession() async throws {
    let endpoint = try HostEndpoint(userInput: "ok-\(UUID().uuidString.lowercased()).test")
    let client = PairingClient(session: session())
    let reply = try await client.pair(endpoint: endpoint, code: "111111", deviceName: "Phone")
    #expect(reply.token == "synthetic-token")
    #expect(PairingWire.shared.requests(to: endpoint.displayName) == 1)
  }

  @Test func aRedirectIsNotFollowed() async throws {
    let host = "redirect-\(UUID().uuidString.lowercased()).test"
    let endpoint = try HostEndpoint(userInput: host)
    await #expect(throws: PairingError.unexpectedResponse(307)) {
      try await PairingClient(session: session()).pair(endpoint: endpoint, code: "222222", deviceName: "Phone")
    }
    #expect(PairingWire.shared.requests(to: host) == 1)
    #expect(PairingWire.shared.requests(to: FakePairingHost.redirectTarget(of: host)) == 0)
  }

  /// Control: the same fake redirect is followed by a session without the refusal, so the test above
  /// is not passing only because the fake never redirects.
  @Test func theFakeRedirectReachesASecondOriginWithoutTheRefusal() async throws {
    let host = "redirect-\(UUID().uuidString.lowercased()).test"
    let endpoint = try HostEndpoint(userInput: host)
    _ = try? await PairingClient(session: session(followingRedirects: true))
      .pair(endpoint: endpoint, code: "333333", deviceName: "Phone")
    #expect(PairingWire.shared.requests(to: FakePairingHost.redirectTarget(of: host)) == 1)
  }

  @Test func anOverBudgetResponseEndsAtTheLimitWithoutCredentials() async throws {
    let host = "large-\(UUID().uuidString.lowercased()).test"
    let endpoint = try HostEndpoint(userInput: host)
    await #expect(throws: PairingError.unexpectedResponse(200)) {
      try await PairingClient(session: session()).pair(endpoint: endpoint, code: "444444", deviceName: "Phone")
    }
    let sent = PairingWire.shared.chunksSent(to: host)
    #expect(sent < FakePairingHost.largeChunkCount, "the client read the whole \(sent)-chunk body")
  }

  @Test func aDeclaredOverBudgetLengthIsRefusedBeforeTheBody() async throws {
    let host = "declared-\(UUID().uuidString.lowercased()).test"
    let endpoint = try HostEndpoint(userInput: host)
    await #expect(throws: PairingError.unexpectedResponse(200)) {
      try await PairingClient(session: session()).pair(endpoint: endpoint, code: "555555", deviceName: "Phone")
    }
  }
}

/// Requests and body chunks the fake host has seen, by host name.
final nonisolated class PairingWire: Sendable {
  static let shared = PairingWire()
  private let requestCounts = Mutex<[String: Int]>([:])
  private let chunks = Mutex<[String: Int]>([:])

  func recordRequest(to host: String) {
    requestCounts.withLock { $0[host, default: 0] += 1 }
  }

  func recordChunk(to host: String) {
    chunks.withLock { $0[host, default: 0] += 1 }
  }

  func requests(to host: String) -> Int {
    requestCounts.withLock { $0[host] ?? 0 }
  }

  func chunksSent(to host: String) -> Int {
    chunks.withLock { $0[host] ?? 0 }
  }
}

/// An in-memory pairing host for `*.test` names. `redirect-*` answers 307 to `elsewhere-<host>`,
/// `large-*` streams a valid but oversized reply in chunks, `declared-*` declares an oversized length,
/// and any other name returns a normal reply.
///
/// The loading system calls `startLoading` and `stopLoading` on one thread with a running run loop, so the
/// chunked body is paced by a run-loop timer on that thread and stops as soon as the client cancels.
final nonisolated class FakePairingHost: URLProtocol {
  static let reply = Data(
    #"{"deviceId":"synthetic-device","hostName":"synthetic-host","token":"synthetic-token"}"#.utf8
  )
  static let chunkSize = 4096
  static let largeChunkCount = 256
  private var timer: Timer?
  private var pending: [Data] = []
  private var host = ""

  static func redirectTarget(of host: String) -> String {
    "elsewhere-\(host)"
  }

  override static func canInit(with request: URLRequest) -> Bool {
    request.url?.host()?.hasSuffix(".test") == true
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url, let host = url.host() else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    PairingWire.shared.recordRequest(to: host)
    if host.hasPrefix("redirect-") {
      redirect(from: url, host: host)
    } else if host.hasPrefix("large-") {
      respond(url: url, headers: ["Content-Type": "application/json"])
      streamLargeBody(host: host)
    } else if host.hasPrefix("declared-") {
      respond(url: url, headers: ["Content-Type": "application/json", "Content-Length": "1048576"])
      client?.urlProtocol(self, didLoad: Self.reply)
      client?.urlProtocolDidFinishLoading(self)
    } else {
      respond(url: url, headers: ["Content-Type": "application/json"])
      client?.urlProtocol(self, didLoad: Self.reply)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {
    timer?.invalidate()
    timer = nil
  }

  private func respond(url: URL, status: Int = 200, headers: [String: String]) {
    guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
    else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
  }

  private func redirect(from url: URL, host: String) {
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.host = Self.redirectTarget(of: host)
    guard let target = components?.url,
          let response = HTTPURLResponse(
            url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString]
          )
    else { return }
    var next = request
    next.url = target
    client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocolDidFinishLoading(self)
  }

  /// A syntactically valid reply padded with whitespace to `largeChunkCount` chunks, delivered one chunk
  /// per millisecond until the client stops the load.
  private func streamLargeBody(host: String) {
    var body = Data(#"{"deviceId":"synthetic-device","#.utf8)
    let tail = Data(#""hostName":"synthetic-host","token":"synthetic-token"}"#.utf8)
    let padding = Self.chunkSize * Self.largeChunkCount - body.count - tail.count
    body.append(Data(repeating: UInt8(ascii: " "), count: padding))
    body.append(tail)
    pending = stride(from: 0, to: body.count, by: Self.chunkSize).map {
      body.subdata(in: $0 ..< min($0 + Self.chunkSize, body.count))
    }
    self.host = host
    let timer = Timer(
      timeInterval: 0.001,
      target: self,
      selector: #selector(sendNextChunk),
      userInfo: nil,
      repeats: true
    )
    RunLoop.current.add(timer, forMode: .common)
    self.timer = timer
  }

  @objc private func sendNextChunk() {
    guard !pending.isEmpty else {
      stopLoading()
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    PairingWire.shared.recordChunk(to: host)
    client?.urlProtocol(self, didLoad: pending.removeFirst())
  }
}
