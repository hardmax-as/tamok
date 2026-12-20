#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
#if canImport(Network)
  import Network
#endif

/// Unit and integration tests for loopback-only `/v1/tunnels/tcp` port forwarding (`TAM-245`).
@Suite(.timeLimit(.minutes(5)))
struct PortForwardServiceTests {
  @Test func serviceRejectsNonLoopbackTargetsWithoutCallingConnector() async {
    let connector = FakeLoopbackConnector()
    let service = PortForwardService(maxConcurrentPerDevice: 2, connector: connector)

    for badHost in ["192.168.1.5", "169.254.169.254", "0.0.0.0", "localhost", "example.com"] {
      await #expect(throws: PortForwardError.invalidTarget) {
        _ = try await service.open(request: PortForwardRequest(host: badHost, port: 3000), deviceId: "d1")
      }
    }
    #expect(connector.dialedTargets.isEmpty)
    #expect(await service.activeCount(for: "d1") == 0)
  }

  @Test func serviceEnforcesConcurrentLimitPerDeviceAndReleasesSlots() async throws {
    let connector = FakeLoopbackConnector()
    let service = PortForwardService(
      maxConcurrentPerDevice: 2, connector: connector, isPortAllowed: { _, _ in true }
    )

    let first = try await service.open(request: PortForwardRequest(host: "127.0.0.1", port: 3000), deviceId: "d1")
    let second = try await service.open(request: PortForwardRequest(host: "::1", port: 5173), deviceId: "d1")
    #expect(await service.activeCount(for: "d1") == 2)

    await #expect(throws: PortForwardError.tunnelLimitReached) {
      _ = try await service.open(request: PortForwardRequest(host: "127.0.0.1", port: 8080), deviceId: "d1")
    }

    let otherDevice = try await service.open(request: PortForwardRequest(host: "127.0.0.1", port: 8080), deviceId: "d2")
    #expect(await service.activeCount(for: "d2") == 1)

    await service.release(id: first.id, deviceId: "d1")
    #expect(await service.activeCount(for: "d1") == 1)
    let third = try await service.open(request: PortForwardRequest(host: "127.0.0.1", port: 8081), deviceId: "d1")
    #expect(await service.activeCount(for: "d1") == 2)

    await service.release(id: second.id, deviceId: "d1")
    await service.release(id: third.id, deviceId: "d1")
    await service.release(id: otherDevice.id, deviceId: "d2")
    #expect(await service.activeCount(for: "d1") == 0)
    #expect(await service.activeCount(for: "d2") == 0)
  }

  @Test func routeRejectsUnauthenticatedAndNonLoopbackRequests() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let tunnelURL = try #require(URL(string: "ws://127.0.0.1:\(host.port)/v1/tunnels/tcp"))

    #if os(Linux)
      let unauth = LinuxWSConnection(request: URLRequest(url: tunnelURL))
      defer { unauth.close() }
      await #expect(throws: (any Error).self) { _ = try await unauth.receiveText(timeout: .seconds(5)) }
      #expect(unauth.upgradeStatusCode == 400)

      var badRequest = URLRequest(url: tunnelURL)
      badRequest.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
      let bad = LinuxWSConnection(request: badRequest)
      defer { bad.close() }
      let badPayload = try #require(String(
        bytes: WireCoding.wireEncoder().encode(PortForwardRequest(host: "192.168.1.9", port: 3000)),
        encoding: .utf8
      ))
      try await bad.sendText(badPayload)
      let badReplyText = try await bad.receiveText(timeout: .seconds(5))
      let badReply = try WireCoding.decoder().decode(PortForwardReply.self, from: Data(badReplyText.utf8))
      #expect(!badReply.ok && badReply.error != nil)
    #else
      let session = URLSession(configuration: .ephemeral)
      defer { session.invalidateAndCancel() }
      let unauthTask = session.webSocketTask(with: URLRequest(url: tunnelURL))
      unauthTask.resume()
      await #expect(throws: (any Error).self) { _ = try await unauthTask.receive() }
      // hummingbird-websocket answers every refused upgrade with 400 (docs/versions).
      #expect((unauthTask.response as? HTTPURLResponse)?.statusCode == 400)

      var badRequest = URLRequest(url: tunnelURL)
      badRequest.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
      let badTask = session.webSocketTask(with: badRequest)
      badTask.resume()
      let badPayload = try #require(String(
        bytes: WireCoding.wireEncoder().encode(PortForwardRequest(host: "192.168.1.9", port: 3000)),
        encoding: .utf8
      ))
      try await badTask.send(.string(badPayload))
      guard case let .string(badReplyText) = try await badTask.receive() else {
        Issue.record("Expected JSON PortForwardReply text frame")
        return
      }
      let badReply = try WireCoding.decoder().decode(PortForwardReply.self, from: Data(badReplyText.utf8))
      #expect(!badReply.ok && badReply.error != nil)
      badTask.cancel()
    #endif
  }

  @Test func routeBridgesLiveLoopbackEchoForPairedDevice() async throws {
    let echo = try await LoopbackEchoServer.start()
    defer { echo.stop() }
    let host = try await TestHost.start(
      portForward: PortForwardService(isPortAllowed: { port, _ in port == echo.port })
    )
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()

    let tunnelURL = try #require(URL(string: "ws://127.0.0.1:\(host.port)/v1/tunnels/tcp"))
    var request = URLRequest(url: tunnelURL)
    request.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
    let openPayload = try #require(String(
      bytes: WireCoding.wireEncoder().encode(
        PortForwardRequest(host: "127.0.0.1", port: echo.port, sessionId: "fixture:docs")
      ),
      encoding: .utf8
    ))
    let sentBytes = Data("GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)
    #if os(Linux)
      let tunnel = LinuxWSConnection(request: request)
      defer { tunnel.close() }
      try await tunnel.sendText(openPayload)
      let openReplyText = try await tunnel.receiveText(timeout: .seconds(5))
      let openReply = try WireCoding.decoder().decode(PortForwardReply.self, from: Data(openReplyText.utf8))
      #expect(openReply == PortForwardReply(ok: true, targetHost: "127.0.0.1", targetPort: echo.port))

      try await tunnel.sendBinary(sentBytes)
      let echoedBytes = try await tunnel.receiveBinary(timeout: .seconds(5))
      #expect(echoedBytes == sentBytes)
    #else
      let session = URLSession(configuration: .ephemeral)
      defer { session.invalidateAndCancel() }
      let tunnel = session.webSocketTask(with: request)
      tunnel.resume()

      try await tunnel.send(.string(openPayload))
      guard case let .string(openReplyText) = try await tunnel.receive() else {
        Issue.record("Expected JSON PortForwardReply text frame")
        return
      }
      let openReply = try WireCoding.decoder().decode(PortForwardReply.self, from: Data(openReplyText.utf8))
      #expect(openReply == PortForwardReply(ok: true, targetHost: "127.0.0.1", targetPort: echo.port))

      try await tunnel.send(.data(sentBytes))
      guard case let .data(echoedBytes) = try await tunnel.receive() else {
        Issue.record("Expected binary tunnel payload")
        return
      }
      #expect(echoedBytes == sentBytes)
      tunnel.cancel(with: .normalClosure, reason: nil)
    #endif
  }

  #if !canImport(Network)
    @Test func posixStreamCloseWakesConcurrentBlockedReadCleanly() async throws {
      var fds: [Int32] = [-1, -1]
      try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &fds) == 0)
      defer { _ = PlatformC.close(fds[1]) }
      let stream = POSIXLoopbackTCPStream(fd: fds[0])
      let reader = Task { try await stream.read(maxLength: 64) }
      try await Task.sleep(for: .milliseconds(30))
      await stream.close()
      let bytes = try await reader.value
      #expect(bytes.isEmpty)
    }
  #endif
}

private final class FakeLoopbackConnector: LoopbackTCPConnector {
  private let dialed = Mutex<[(String, Int)]>([])

  var dialedTargets: [(String, Int)] {
    dialed.withLock { $0 }
  }

  func connect(host: String, port: Int, timeout _: Duration) async throws(PortForwardError) -> any LoopbackTCPStream {
    dialed.withLock { $0.append((host, port)) }
    return FakeLoopbackStream()
  }
}

private final class FakeLoopbackStream: LoopbackTCPStream {
  func read(maxLength _: Int) async throws -> Data {
    Data()
  }

  func write(_: Data) async throws {}
  func closeWrite() async {}
  func close() async {}
}

#if canImport(Network)
  /// Minimal loopback-only TCP echo server for integration tests (binds `127.0.0.1:0`).
  private final class LoopbackEchoServer: Sendable {
    let port: Int
    private let listener: NWListener

    private init(listener: NWListener, port: Int) {
      self.listener = listener
      self.port = port
    }

    static func start() async throws -> LoopbackEchoServer {
      let params = NWParameters.tcp
      params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
      let listener = try NWListener(using: params)
      let queue = DispatchQueue(label: "tamok.test.echo")
      listener.newConnectionHandler = { connection in
        connection.start(queue: queue)
        Self.pump(connection)
      }
      let boundPort: Int = try await withCheckedThrowingContinuation { continuation in
        let resumed = Mutex(false)
        listener.stateUpdateHandler = { state in
          switch state {
          case .ready:
            guard resumed.withLock({ value in defer { value = true }; return !value }) else { return }
            continuation.resume(returning: Int(listener.port?.rawValue ?? 0))
          case let .failed(error):
            guard resumed.withLock({ value in defer { value = true }; return !value }) else { return }
            continuation.resume(throwing: error)
          default:
            break
          }
        }
        listener.start(queue: queue)
      }
      return LoopbackEchoServer(listener: listener, port: boundPort)
    }

    private static func pump(_ connection: NWConnection) {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, isComplete, error in
        if let data, !data.isEmpty {
          connection.send(content: data, completion: .contentProcessed { sendErr in
            if sendErr != nil {
              connection.cancel()
            } else {
              Self.pump(connection)
            }
          })
        } else if isComplete || error != nil {
          connection.cancel()
        }
      }
    }

    func stop() {
      listener.cancel()
    }
  }
#else
  /// Minimal POSIX loopback TCP echo server for Linux integration tests (binds `127.0.0.1:0`).
  private final class LoopbackEchoServer: Sendable {
    let port: Int
    private let fdState: Mutex<Int32>

    private init(fd: Int32, port: Int) {
      fdState = Mutex(fd)
      self.port = port
    }

    static func start() async throws -> LoopbackEchoServer {
      let fd = socket(AF_INET, PlatformSocket.stream, 0)
      guard fd >= 0 else { throw PortForwardError.connectFailed("echo socket") }
      var one: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
      addr.sin_port = 0
      let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.stride))
        }
      }
      guard bound == 0, listen(fd, 8) == 0 else {
        _ = PlatformC.close(fd)
        throw PortForwardError.connectFailed("echo bind/listen")
      }
      var assigned = sockaddr_in()
      var len = socklen_t(MemoryLayout<sockaddr_in>.stride)
      _ = withUnsafeMutablePointer(to: &assigned) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          getsockname(fd, $0, &len)
        }
      }
      let server = LoopbackEchoServer(fd: fd, port: Int(UInt16(bigEndian: assigned.sin_port)))
      DispatchQueue.global(qos: .userInitiated).async { server.acceptLoop() }
      return server
    }

    private func acceptLoop() {
      while true {
        let serverFD = fdState.withLock { $0 }
        guard serverFD >= 0 else { return }
        let clientFD = accept(serverFD, nil, nil)
        guard clientFD >= 0 else { return }
        DispatchQueue.global(qos: .userInitiated).async { Self.echo(clientFD) }
      }
    }

    private static func echo(_ fd: Int32) {
      defer { _ = PlatformC.close(fd) }
      var buffer = [UInt8](repeating: 0, count: 16384)
      while true {
        let n = PlatformC.read(fd, &buffer, buffer.count)
        guard n > 0 else { return }
        var offset = 0
        while offset < n {
          let w = buffer.withUnsafeBytes { raw in
            send(fd, raw.baseAddress?.advanced(by: offset), n - offset, PlatformSocket.sendNoSignalFlags)
          }
          guard w > 0 else { return }
          offset += w
        }
      }
    }

    func stop() {
      let fd = fdState.withLock { current -> Int32 in
        defer { current = -1 }
        return current
      }
      if fd >= 0 {
        _ = shutdown(fd, Int32(SHUT_RDWR))
        _ = PlatformC.close(fd)
      }
    }
  }
#endif
