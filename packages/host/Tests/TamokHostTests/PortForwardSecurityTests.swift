import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Security, audit-log, Origin-check, port-allowlist, and half-close drain tests for `/v1/tunnels/tcp` (`TAM-245`).
@Suite(.timeLimit(.minutes(5)))
struct PortForwardSecurityTests {
  @Test func serviceFailsClosedByDefaultAndRefusesReservedAndUnadvertisedPorts() async throws {
    let connector = RecordingConnector()
    let failClosed = PortForwardService(connector: connector)
    await #expect(throws: PortForwardError.portNotAllowed) {
      _ = try await failClosed.open(request: PortForwardRequest(host: "127.0.0.1", port: 3000), deviceId: "d1")
    }
    #expect(connector.dialed.withLock { $0.isEmpty })

    let restricted = PortForwardService(
      connector: connector,
      reservedPorts: { [47800] },
      isPortAllowed: { port, sessionId in
        (port == 47800 || port == 3000) && (sessionId == nil || sessionId == "s1")
      }
    )

    // Reserved host port is refused even if allowlist returns true.
    await #expect(throws: PortForwardError.portNotAllowed) {
      _ = try await restricted.open(request: PortForwardRequest(host: "127.0.0.1", port: 47800), deviceId: "d1")
    }
    // Unadvertised port is refused.
    await #expect(throws: PortForwardError.portNotAllowed) {
      _ = try await restricted.open(request: PortForwardRequest(host: "127.0.0.1", port: 8080), deviceId: "d1")
    }
    // Session mismatch is refused.
    await #expect(throws: PortForwardError.portNotAllowed) {
      _ = try await restricted.open(
        request: PortForwardRequest(host: "127.0.0.1", port: 3000, sessionId: "s2"), deviceId: "d1"
      )
    }
    // Advertised non-reserved port succeeds.
    let opened = try await restricted.open(
      request: PortForwardRequest(host: "127.0.0.1", port: 3000, sessionId: "s1"), deviceId: "d1"
    )
    #expect(opened.target.port == 3000)
    await restricted.release(id: opened.id, deviceId: "d1")
    #expect(connector.dialed.withLock { $0.map { "\($0.0):\($0.1)" } } == ["127.0.0.1:3000"])
  }

  @Test func sessionResourceSourceChecksLiveAdvertisedPortsWithoutStaleCacheWhenIdle() async {
    let advertised = Mutex<[ListeningPort]>([ListeningPort(
      port: 3000,
      host: "127.0.0.1",
      processName: "node",
      pid: 100
    )])
    let source = SessionResourceSource(
      interval: .seconds(60),
      kernel: SessionResourceSource.Kernel(
        table: { [100: ProcessNode(pid: 100, parent: 1, start: 0, zombie: false)] },
        read: { _ in .usage(cpu: 0, children: 0, memory: 1024) },
        ports: { pid in pid == 100 ? advertised.withLock { $0 } : [] }
      ),
      now: { Date(timeIntervalSince1970: 1_800_000_000) },
      roots: { ["s1": [100]] }
    )

    #expect(await source.isAdvertising(port: 3000, sessionId: "s1"))
    #expect(await source.isAdvertising(port: 3000, sessionId: nil))
    #expect(await !source.isAdvertising(port: 3000, sessionId: "s2"))
    #expect(await !source.isAdvertising(port: 8080, sessionId: "s1"))

    // Once the process stops listening while no subscriber is active, authorization revokes immediately.
    advertised.withLock { $0 = [] }
    #expect(await !source.isAdvertising(port: 3000, sessionId: "s1"))
  }

  @Test func routeRejectsBrowserOriginHeader() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let tunnelURL = try #require(URL(string: "ws://127.0.0.1:\(host.port)/v1/tunnels/tcp"))

    var request = URLRequest(url: tunnelURL)
    request.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
    request.setValue("https://evil.example", forHTTPHeaderField: "Origin")

    #if os(Linux)
      let conn = LinuxWSConnection(request: request)
      defer { conn.close() }
      await #expect(throws: (any Error).self) { _ = try await conn.receiveText(timeout: .seconds(5)) }
      #expect(conn.upgradeStatusCode == 400)
    #else
      let session = URLSession(configuration: .ephemeral)
      defer { session.invalidateAndCancel() }
      let task = session.webSocketTask(with: request)
      task.resume()
      await #expect(throws: (any Error).self) { _ = try await task.receive() }
      #expect((task.response as? HTTPURLResponse)?.statusCode == 400)
    #endif
  }

  @Test func routeRefusesHostOwnPortAndRecordsAuditEntriesForRefusalsAndOpens() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let tunnelURL = try #require(URL(string: "ws://127.0.0.1:\(host.port)/v1/tunnels/tcp"))

    let selfReply = try await openHandshakeReply(
      url: tunnelURL, token: device.token,
      request: PortForwardRequest(host: "127.0.0.1", port: host.port, sessionId: "fixture:docs")
    )
    #expect(!selfReply.ok && selfReply.error != nil)

    let unadvertisedReply = try await openHandshakeReply(
      url: tunnelURL, token: device.token,
      request: PortForwardRequest(host: "127.0.0.1", port: 59999, sessionId: "fixture:docs")
    )
    #expect(!unadvertisedReply.ok && unadvertisedReply.error != nil)

    let auditEntries = await host.runtime.audit.entries().filter { $0.kind == .portForward }
    #expect(auditEntries.contains {
      $0.deviceId == device.deviceId && $0.result == AuditEntry.requested
        && $0.detail?.contains("127.0.0.1:\(host.port)") == true
    })
    #expect(auditEntries.contains {
      $0.deviceId == device.deviceId && $0.result == PortForwardCloseReason.invalidTarget.rawValue
        && $0.detail?.contains("127.0.0.1:\(host.port)") == true
    })
    #expect(auditEntries.contains {
      $0.deviceId == device.deviceId && $0.result == PortForwardCloseReason.invalidTarget.rawValue
        && $0.detail?.contains("127.0.0.1:59999") == true
    })

    // Successful open also writes an `"ok"` audit entry with sessionId, target, and peer.
    let stream = ImmediateEOFStream()
    let allowedHost = try await TestHost.start(
      portForward: PortForwardService(
        connector: FixedStreamConnector(stream: stream),
        isPortAllowed: { port, _ in port == 4321 }
      )
    )
    defer { Task { await allowedHost.stop() } }
    let allowedDevice = try await allowedHost.pairDevice()
    let allowedURL = try #require(URL(string: "ws://127.0.0.1:\(allowedHost.port)/v1/tunnels/tcp"))
    let okReply = try await openHandshakeReply(
      url: allowedURL, token: allowedDevice.token,
      request: PortForwardRequest(host: "127.0.0.1", port: 4321, sessionId: "fixture:docs")
    )
    #expect(okReply == PortForwardReply(ok: true, targetHost: "127.0.0.1", targetPort: 4321))
    let outcomes = await allowedHost.runtime.audit.outcomes().filter { $0.kind == .portForward }
    #expect(outcomes.contains {
      $0.deviceId == allowedDevice.deviceId && $0.sessionId == "fixture:docs" && $0.result == "ok"
        && $0.detail?.contains("127.0.0.1:4321") == true
    })
  }

  @Test func halfCloseDrainsTrailingTCPBytesBeforeClosingStream() async throws {
    let stream = HalfCloseDrainStream(trailingBytes: Data("HTTP/1.1 200 OK\r\n\r\ntrailing-body".utf8))
    let service = PortForwardService(
      idleTimeout: .seconds(30),
      halfCloseDrainTimeout: .seconds(5),
      connector: FixedStreamConnector(stream: stream),
      isPortAllowed: { port, _ in port == 4321 }
    )
    let host = try await TestHost.start(portForward: service)
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let tunnelURL = try #require(URL(string: "ws://127.0.0.1:\(host.port)/v1/tunnels/tcp"))
    var request = URLRequest(url: tunnelURL)
    request.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
    let openPayload = try #require(String(
      bytes: WireCoding.wireEncoder().encode(PortForwardRequest(host: "127.0.0.1", port: 4321)),
      encoding: .utf8
    ))

    #if os(Linux)
      let tunnel = LinuxWSConnection(request: request)
      try await tunnel.sendText(openPayload)
      _ = try await tunnel.receiveText(timeout: .seconds(5))
      try await tunnel.sendBinary(Data("GET / HTTP/1.1\r\n\r\n".utf8))
      tunnel.close()
    #else
      let session = URLSession(configuration: .ephemeral)
      defer { session.invalidateAndCancel() }
      let tunnel = session.webSocketTask(with: request)
      tunnel.resume()
      try await tunnel.send(.string(openPayload))
      _ = try await tunnel.receive()
      try await tunnel.send(.data(Data("GET / HTTP/1.1\r\n\r\n".utf8)))
      tunnel.cancel(with: .normalClosure, reason: nil)
    #endif

    // Wait for the server's bridge to finish half-close drain and release the tunnel slot.
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
      if await service.activeCount(for: device.deviceId) == 0, stream.closedCount > 0 {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(stream.writeClosed)
    #expect(stream.drainedTrailingBeforeClose)
    #expect(await service.activeCount(for: device.deviceId) == 0)
  }

  @Test func peerInitiatedCloseTearsDownPromptlyWithoutWaitingForIdleTimeout() async throws {
    let stream = ImmediateEOFStream()
    let service = PortForwardService(
      idleTimeout: .seconds(60),
      halfCloseDrainTimeout: .seconds(5),
      connector: FixedStreamConnector(stream: stream),
      isPortAllowed: { port, _ in port == 4322 }
    )
    let host = try await TestHost.start(portForward: service)
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let tunnelURL = try #require(URL(string: "ws://127.0.0.1:\(host.port)/v1/tunnels/tcp"))
    var request = URLRequest(url: tunnelURL)
    request.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
    let openPayload = try #require(String(
      bytes: WireCoding.wireEncoder().encode(PortForwardRequest(host: "127.0.0.1", port: 4322)),
      encoding: .utf8
    ))

    let started = ContinuousClock.now
    #if os(Linux)
      let tunnel = LinuxWSConnection(request: request)
      defer { tunnel.close() }
      try await tunnel.sendText(openPayload)
      _ = try await tunnel.receiveText(timeout: .seconds(5))
      await #expect(throws: (any Error).self) { _ = try await tunnel.receiveBinary(timeout: .seconds(5)) }
    #else
      let session = URLSession(configuration: .ephemeral)
      defer { session.invalidateAndCancel() }
      let tunnel = session.webSocketTask(with: request)
      tunnel.resume()
      try await tunnel.send(.string(openPayload))
      _ = try await tunnel.receive()
      await #expect(throws: (any Error).self) { _ = try await tunnel.receive() }
      tunnel.cancel()
    #endif

    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
      if await service.activeCount(for: device.deviceId) == 0 {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(await service.activeCount(for: device.deviceId) == 0)
  }

  private func openHandshakeReply(
    url: URL, token: String, request payload: PortForwardRequest
  ) async throws -> PortForwardReply {
    var request = URLRequest(url: url)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let json = try #require(String(bytes: WireCoding.wireEncoder().encode(payload), encoding: .utf8))
    #if os(Linux)
      let conn = LinuxWSConnection(request: request)
      defer { conn.close() }
      try await conn.sendText(json)
      let replyText = try await conn.receiveText(timeout: .seconds(5))
      return try WireCoding.decoder().decode(PortForwardReply.self, from: Data(replyText.utf8))
    #else
      let session = URLSession(configuration: .ephemeral)
      defer { session.invalidateAndCancel() }
      let task = session.webSocketTask(with: request)
      task.resume()
      defer { task.cancel() }
      try await task.send(.string(json))
      guard case let .string(replyText) = try await task.receive() else {
        throw TimeoutError()
      }
      return try WireCoding.decoder().decode(PortForwardReply.self, from: Data(replyText.utf8))
    #endif
  }
}

private final class RecordingConnector: LoopbackTCPConnector {
  let dialed = Mutex<[(String, Int)]>([])

  func connect(host: String, port: Int, timeout _: Duration) async throws(PortForwardError) -> any LoopbackTCPStream {
    dialed.withLock { $0.append((host, port)) }
    return ImmediateEOFStream()
  }
}

private struct FixedStreamConnector: LoopbackTCPConnector {
  let stream: any LoopbackTCPStream

  func connect(
    host _: String,
    port _: Int,
    timeout _: Duration
  ) async throws(PortForwardError) -> any LoopbackTCPStream {
    stream
  }
}

private final class ImmediateEOFStream: LoopbackTCPStream {
  func read(maxLength _: Int) async throws -> Data {
    Data()
  }

  func write(_: Data) async throws {}
  func closeWrite() async {}
  func close() async {}
}

/// Delivers `trailingBytes` only after `closeWrite()` (simulating a peer that responds after client FIN),
/// failing if `close()` aborts the stream before trailing response bytes drain.
private final class HalfCloseDrainStream: LoopbackTCPStream {
  private struct State {
    var writeClosed = false
    var deliveredTrailing = false
    var drainedBeforeClose = false
    var closedCount = 0
    var waiter: CheckedContinuation<Void, Never>?
  }

  private let trailingBytes: Data
  private let state = Mutex(State())

  init(trailingBytes: Data) {
    self.trailingBytes = trailingBytes
  }

  var writeClosed: Bool {
    state.withLock { $0.writeClosed }
  }

  var drainedTrailingBeforeClose: Bool {
    state.withLock { $0.drainedBeforeClose }
  }

  var closedCount: Int {
    state.withLock { $0.closedCount }
  }

  func read(maxLength _: Int) async throws -> Data {
    let shouldWait = state.withLock { !$0.writeClosed && $0.closedCount == 0 }
    if shouldWait {
      await withCheckedContinuation { continuation in
        let ready = state.withLock { s -> Bool in
          guard !s.writeClosed, s.closedCount == 0 else { return true }
          s.waiter = continuation
          return false
        }
        if ready {
          continuation.resume()
        }
      }
      try? await Task.sleep(for: .milliseconds(40))
    }
    return state.withLock { s -> Data in
      guard s.closedCount == 0, s.writeClosed, !s.deliveredTrailing else { return Data() }
      s.deliveredTrailing = true
      s.drainedBeforeClose = true
      return trailingBytes
    }
  }

  func write(_: Data) async throws {}

  func closeWrite() async {
    let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
      s.writeClosed = true
      defer { s.waiter = nil }
      return s.waiter
    }
    waiter?.resume()
  }

  func close() async {
    let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
      s.closedCount += 1
      defer { s.waiter = nil }
      return s.waiter
    }
    waiter?.resume()
  }
}
