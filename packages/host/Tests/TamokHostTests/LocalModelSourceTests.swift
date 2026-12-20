import Foundation
import Hummingbird
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LocalModelSourceTests {
  /// Hand-written examples of the documented shapes. Only the fixture values are invented.
  private static let bodies: [LocalModelEndpoint: String] = [
    .running: """
    {"models":[{"name":"small","size":4000,"size_vram":3000,"expires_at":"2026-12-06T14:04:10.123456+02:00"}]}
    """,
    .installed: #"{"models":[{"name":"small","size":2000},{"name":"large","size":8000}]}"#,
    .studio: #"{"object":"list","data":[{"id":"studio-model","object":"model"},{"id":"other","object":"model"}]}"#,
    .studioDetails: """
    {"models":[{"key":"studio-model","size_bytes":2000,"loaded_instances":[{"id":"studio-model"}]}]}
    """,
    .mlx: #"{"object":"list","data":[{"id":"/private/example/small-mlx","object":"model","created":1}]}"#,
  ]

  @Test func probesAreLazyCoalescedAndCached() async throws {
    let calls = Mutex<[LocalModelEndpoint]>([])
    let time = LockedValue(ContinuousClock.now)
    let source = LocalModelSource(read: { endpoint in
      calls.withLock { $0.append(endpoint) }
      try await Task.sleep(for: .milliseconds(10))
      return Data((Self.bodies[endpoint] ?? "").utf8)
    }, now: { time.value })
    #expect(calls.withLock { $0.isEmpty })
    async let one = source.sample()
    async let two = source.sample()
    let (first, second) = await (one, two)
    #expect(first == second)
    #expect(first.map(\.provider) == [.ollama, .lmStudio, .mlx])
    let ollama = first[0].models
    #expect(ollama.map(\.name) == ["small", "large"])
    #expect(ollama.map(\.state) == [.loaded, .installed])
    #expect(ollama.first?.vramBytes == 3000)
    let expires = try #require(ollama.first?.expiresAt)
    #expect(abs(expires.timeIntervalSince1970 - 1_796_558_650.123456) < 0.001)
    #expect(first[1].models.map(\.state) == [.loaded, .available])
    #expect(first[1].models.first?.sizeBytes == 2000)
    #expect(first[2].models == [.init("small-mlx", state: .available)])
    _ = await source.sample()
    #expect(calls.withLock { $0.count } == LocalModelEndpoint.allCases.count)
    time.value = time.value.advanced(by: .seconds(16))
    _ = await source.sample()
    #expect(calls.withLock { $0.count } == 2 * LocalModelEndpoint.allCases.count)
  }

  @Test func missingMalformedAndOversizedRepliesLeaveOtherServersAlone() async {
    let source = LocalModelSource { endpoint in
      switch endpoint {
      case .running: throw URLError(.cannotConnectToHost)
      case .installed: Data(#"{"models":[]}"#.utf8)
      case .studio: Data((Self.bodies[.studio] ?? "").utf8)
      case .studioDetails: Data(repeating: 0x20, count: LocalModelHTTP.maxBytes + 1)
      case .mlx: Data("<html>unrelated service</html>".utf8)
      case .llamaCpp: throw URLError(.cannotConnectToHost)
      }
    }
    let servers = await source.sample()
    #expect(servers == [
      .init(provider: .ollama, models: []),
      .init(provider: .lmStudio, models: [.init("studio-model", state: .available), .init("other", state: .available)]),
    ])
    let absent = LocalModelSource { _ in throw URLError(.cannotConnectToHost) }
    #expect(await absent.sample().isEmpty)
  }

  @Test func localWorkspaceCommandAcceptsNoEndpointOverride() throws {
    #expect(try TamokCommandLine.parse(["local-models"]) == .localModels)
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["local-models", "other"]) }
  }

  @Test func pairedHostOnlySendsInventoryOnRequest() async throws {
    let host = try await TestHost.start(fixtureCode: "models")
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.send(.hello(Hello(deviceId: device.deviceId, lastSeq: nil)))
    try await client.send(.ping(nonce: 123))
    let before = try await client.receive(until: { frames in
      frames.contains(.pong(nonce: 123)) && frames.contains {
        if case .hostStatus = $0 {
          true
        } else {
          false
        }
      }
    })
    #expect(before.contains {
      if case let .hostStatus(status) = $0 {
        status.localModelsVersion == 1
      } else {
        false
      }
    })
    #expect(!before.contains {
      if case .localModels = $0 {
        true
      } else {
        false
      }
    })
    try await client.send(.readLocalModels(requestId: "models"))
    let reply = try await client.receive(until: { $0.contains(.writeResult(requestId: "models", error: nil)) })
    #expect(reply.contains(.localModels([])))
  }

  @Test func loopbackHTTPRejectsSlowLargeAndRedirectedResponses() async throws {
    let redirectsFollowed = LockedValue(false)
    let router = Router()
    router.get("/api/ps") { _, _ in
      try await Task.sleep(for: .seconds(3))
      return "slow"
    }
    router.get("/api/tags") { _, _ in String(repeating: "x", count: LocalModelHTTP.maxBytes + 1) }
    router.get("/v1/models") { _, _ in Response(status: .found, headers: [.location: "/other"]) }
    router.get("/other") { _, _ in
      redirectsFollowed.value = true
      return "redirected"
    }
    router.get("/api/v1/models") { _, _ in #"{"models":[]}"# }
    let (ports, bound) = AsyncStream.makeStream(of: Int.self)
    let app = Application(
      router: router,
      configuration: .init(address: .hostname("127.0.0.1", port: 0)),
      onServerRunning: { channel in
        if let port = channel.localAddress?.port {
          bound.yield(port)
        }
        bound.finish()
      }
    )
    let server = Task { try await app.run() }
    defer { server.cancel() }
    var iterator = ports.makeAsyncIterator()
    let port = try #require(await iterator.next())
    let http = LocalModelHTTP(timeout: 1)
    #expect(try await http.get(.studioDetails, port: port) == Data(#"{"models":[]}"#.utf8))
    await #expect(throws: URLError.self) { try await http.get(.installed, port: port) }
    await #expect(throws: URLError.self) { try await http.get(.studio, port: port) }
    await #expect(throws: URLError.self) { try await http.get(.running, port: port) }
    #expect(!redirectsFollowed.value)
  }
}
