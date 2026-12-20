import Foundation
import Network
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// Unit tests for listening-port resource sanitization, formatting, and `PortForwardManager` (`TAM-245`).
@Suite(.timeLimit(.minutes(5)))
struct PortForwardClientTests {
  @Test func sessionResourceBoardSanitizesListeningPortsAndPreservesNilWhenEmpty() {
    let board = SessionResourceBoard()
    let entry = board.entry(for: "zmx:dev")
    #expect(board.sessionId(for: entry) == "zmx:dev")

    board.apply(SessionResources(asOf: Date(), sessions: [
      "zmx:dev": SessionResourceUsage(
        cpuPercent: 12.0,
        memoryBytes: 64 * 1_048_576,
        processes: 3,
        unreadable: 0,
        listeningPorts: [
          ListeningPort(port: 0, host: "127.0.0.1"),
          ListeningPort(port: 3000, host: "192.168.1.9"),
          ListeningPort(port: 5173, host: "::1", processName: "vite\n", pid: 42),
        ]
      ),
      "zmx:empty": SessionResourceUsage(
        cpuPercent: 1.0,
        memoryBytes: 1_048_576,
        processes: 1,
        unreadable: 0,
        listeningPorts: [ListeningPort(port: 99999, host: "127.0.0.1")]
      ),
    ]))

    #expect(entry.usage?.listeningPorts == [
      ListeningPort(port: 5173, host: "::1", processName: "vite", pid: 42),
    ])
    #expect(board.entry(for: "zmx:empty").usage?.listeningPorts == nil)
  }

  @Test func resourceTextFormatsPortsAndUrlsCleanly() throws {
    let port = ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 10)
    #expect(ResourceText.portLabel(port) == ":3000")
    #expect(ResourceText.portDetail(port) == ":3000 · node")
    #expect(ResourceText.localURL(port: 3000)?.absoluteString == "http://127.0.0.1:3000")
    #expect(ResourceText.localURL(port: 0) == nil)

    let endpoint = try HostEndpoint(userInput: "https://studio.tailnet.ts.net")
    #expect(ResourceText.directTailscaleURL(endpoint: endpoint, port: 5173)?.absoluteString
      == "http://studio.tailnet.ts.net:5173")
    #expect(PortForwardEndpoint.tunnelURL(for: endpoint).absoluteString
      == "wss://studio.tailnet.ts.net/v1/tunnels/tcp")

    let plain = SessionResourceUsage(cpuPercent: 10, memoryBytes: 10_485_760, processes: 2, unreadable: 0)
    let withPorts = SessionResourceUsage(
      cpuPercent: 10, memoryBytes: 10_485_760, processes: 2, unreadable: 0, listeningPorts: [port]
    )
    let posix = Locale(identifier: "en_US_POSIX")
    #expect(!ResourceText.spoken(plain, locale: posix).contains("listening"))
    #expect(ResourceText.spoken(withPorts, locale: posix).contains("listening on :3000"))
  }

  @Test func managerOpensReusesBridgesBytesAndClosesLoopbackForwards() async throws {
    let factory = EchoTunnelFactory()
    let manager = PortForwardManager(socketFactory: factory, verifyOnOpen: true)
    defer { manager.closeAll() }

    let endpoint = try PortForwardEndpoint(
      hostId: "host-1",
      hostName: "Studio",
      tunnelURL: #require(URL(string: "wss://studio.tailnet.ts.net/v1/tunnels/tcp")),
      token: "secret-token"
    )
    let port = ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 100)

    let first = await manager.openForward(endpoint: endpoint, sessionId: "zmx:web", port: port)
    #expect(first.status == .active)
    #expect(first.localPort > 0)
    #expect(first.localURLString == "http://127.0.0.1:\(first.localPort)")
    #expect(manager.activeForwards.count == 1)

    // Clicking the same port again reuses the existing active forward.
    let reused = await manager.openForward(endpoint: endpoint, sessionId: "zmx:web", port: port)
    #expect(reused.id == first.id)
    #expect(manager.activeForwards.count == 1)

    // Verify local loopback TCP client actually bridges bytes through the tunnel factory.
    let echoed = try await roundTripLoopbackTCP(port: first.localPort, payload: Data("ping-tamok".utf8))
    #expect(echoed == Data("ping-tamok".utf8))

    // Close one forward cleanly.
    manager.close(id: first.id)
    #expect(manager.activeForwards.isEmpty)
    #expect(manager.forwards.isEmpty)
  }

  @Test func managerSurfacesHostRefusalAndEnforcesConcurrentLimit() async throws {
    let refusedFactory = EchoTunnelFactory(refuseWith: "Port 4000 refused")
    let manager = PortForwardManager(socketFactory: refusedFactory, verifyOnOpen: true)
    let endpoint = try PortForwardEndpoint(
      hostId: "host-1",
      hostName: "Studio",
      tunnelURL: #require(URL(string: "wss://studio.tailnet.ts.net/v1/tunnels/tcp")),
      token: "tok"
    )
    let failed = await manager.openForward(
      endpoint: endpoint,
      sessionId: "zmx:web",
      port: ListeningPort(port: 4000, host: "127.0.0.1")
    )
    #expect(failed.status == .failed("Port 4000 refused"))
    #expect(manager.activeForwards.isEmpty)

    let okManager = PortForwardManager(socketFactory: EchoTunnelFactory(), verifyOnOpen: false)
    defer { okManager.closeAll() }
    for port in 3001 ... (3000 + PortForwardLimits.maxConcurrentTunnelsPerDevice) {
      let opened = await okManager.openForward(
        endpoint: endpoint, sessionId: "zmx:web", port: ListeningPort(port: port, host: "127.0.0.1")
      )
      #expect(opened.status == .active)
    }
    let overCap = await okManager.openForward(
      endpoint: endpoint, sessionId: "zmx:web", port: ListeningPort(port: 3999, host: "127.0.0.1")
    )
    #expect(!overCap.isActive)
    okManager.closeAll()
    #expect(okManager.activeForwards.isEmpty)
  }

  private func roundTripLoopbackTCP(port: Int, payload: Data) async throws -> Data {
    let nwPort = try #require(NWEndpoint.Port(rawValue: UInt16(port)))
    let queue = DispatchQueue(label: "tamok.test.client.tcp")
    let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
    defer { connection.cancel() }

    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      let resumed = Mutex(false)
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready:
          guard resumed.withLock({ defer { $0 = true }; return !$0 }) else { return }
          continuation.resume()
        case let .failed(error):
          guard resumed.withLock({ defer { $0 = true }; return !$0 }) else { return }
          continuation.resume(throwing: error)
        default:
          break
        }
      }
      connection.start(queue: queue)
    }

    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      connection.send(content: payload, completion: .contentProcessed { error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume()
        }
      })
    }

    return try await withCheckedThrowingContinuation { continuation in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: data ?? Data())
        }
      }
    }
  }
}

private final nonisolated class EchoTunnelFactory: TunnelWebSocketFactory {
  let refuseWith: String?

  init(refuseWith: String? = nil) {
    self.refuseWith = refuseWith
  }

  func open(endpoint _: PortForwardEndpoint) async throws -> any TunnelWebSocketConnection {
    EchoTunnelConnection(refuseWith: refuseWith)
  }
}

private actor EchoTunnelConnection: TunnelWebSocketConnection {
  private let refuseWith: String?
  private var queue: [TunnelWebSocketMessage] = []
  private var waiters: [CheckedContinuation<TunnelWebSocketMessage, any Error>] = []
  private var closed = false

  init(refuseWith: String?) {
    self.refuseWith = refuseWith
  }

  func sendText(_ text: String) async throws {
    let request = try WireCoding.decoder().decode(PortForwardRequest.self, from: Data(text.utf8))
    let reply = if let refuseWith {
      PortForwardReply(ok: false, error: refuseWith)
    } else {
      PortForwardReply(ok: true, targetHost: request.host, targetPort: request.port)
    }
    let encoded = try String(bytes: WireCoding.wireEncoder().encode(reply), encoding: .utf8) ?? "{}"
    enqueue(.text(encoded))
  }

  func sendBinary(_ data: Data) async throws {
    enqueue(.binary(data))
  }

  func receive() async throws -> TunnelWebSocketMessage {
    if !queue.isEmpty {
      return queue.removeFirst()
    }
    if closed {
      throw URLError(.cancelled)
    }
    return try await withCheckedThrowingContinuation { waiters.append($0) }
  }

  func close() async {
    closed = true
    let pending = waiters
    waiters.removeAll()
    pending.forEach { $0.resume(throwing: URLError(.cancelled)) }
  }

  private func enqueue(_ message: TunnelWebSocketMessage) {
    if !waiters.isEmpty {
      waiters.removeFirst().resume(returning: message)
    } else {
      queue.append(message)
    }
  }
}
