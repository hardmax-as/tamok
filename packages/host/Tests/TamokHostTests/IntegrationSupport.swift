import Foundation
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A real `tamok-host` server on a random loopback port with a `FixtureSource`, in a temp data dir.
struct TestHost {
  let runtime: HostRuntime
  let fixture: FixtureSource
  let port: Int
  let task: Task<Void, any Error>
  /// The throwaway home the settings service installs hooks into (TAM-50). Never the real one.
  let home: URL

  var base: URL {
    URL(string: "http://127.0.0.1:\(port)") ?? URL(fileURLWithPath: "/")
  }

  static func start(
    allowedLogins: [String] = [],
    requireIdentity: Bool? = nil,
    hookTimeout: Duration = .seconds(30),
    clock: any Clock<Duration> = .continuous,
    holdWhenUnreachable: Bool = true,
    pushClient: APNsClient? = nil,
    pushRelay: PushRelaySender? = nil,
    previewKeys: any DevicePreviewKeys = FixturePreviewKeys(),
    directory: URL? = nil,
    earnings: EarningsSource? = nil,
    interruptWait: Duration = .seconds(5),
    fixtureCode: String? = nil,
    changes: ChangesService = ChangesService(),
    onRestart: @escaping @Sendable () async -> Void = {},
    limits: UsageLimitsSource? = nil,
    repos: RepoCatalogSource? = nil,
    agentMarks: InstalledAgentMarkSource? = nil,
    settingsRestart: (@Sendable () async -> Void)? = nil,
    njunisReachable: Bool = false,
    njunisInstaller: NjunisInstaller? = nil,
    outboxBudget: Outbox.Budget = .standard,
    port: Int = 0,
    fallsBackToAnyPort: Bool = false,
    portForward: PortForwardService? = nil,
    configure: (inout HostConfig) -> Void = { _ in }
  ) async throws -> TestHost {
    var config = try HostConfig(
      port: port,
      dataDirectory: directory ?? makeTempDirectory(),
      allowedTailscaleLogins: allowedLogins,
      requireTailscaleIdentity: requireIdentity,
      hookHoldTimeout: hookTimeout,
      refreshInterval: .milliseconds(200),
      screenInterval: .milliseconds(50),
      transcriptInterval: .milliseconds(100),
      hostName: "test-mac"
    )
    config.holdHooksWhenUnreachable = holdWhenUnreachable
    config.fallsBackToAnyPort = fallsBackToAnyPort
    config.interruptWait = interruptWait
    config.outboxBudget = outboxBudget
    configure(&config)
    config.pushEnabled = pushClient != nil || pushRelay != nil
    config.pushRelay = pushRelay != nil
    config.pushRelayOrigin = pushRelay?.origin ?? config.pushRelayOrigin
    // Hummingbird logs "Waiting on child channel: CancellationError()" at error level when a test
    // cancels the server; keep test output readable.
    setenv("LOG_LEVEL", "critical", 1)
    let fixture = FixtureSource(id: "fixture")
    await fixture.seedDemo()
    let control = fixtureCode.map { FixtureControl(code: $0, sources: [fixture], restart: onRestart) }
    let home = try makeTempDirectory()
    var settings = HostSettingsService.Environment(
      home: home,
      executablePath: "/usr/local/bin/tamok-host",
      terminals: SourceRegistration.fixtureTerminals,
      njunisReachable: { njunisReachable },
      restart: settingsRestart
    )
    settings.njunisInstaller = njunisInstaller
    let runtime = try HostRuntime(
      config: config, clock: clock, pushClient: pushClient, pushRelay: pushRelay, earnings: earnings, fixtures: control,
      previewKeys: previewKeys,
      limits: limits,
      changes: changes, repos: repos, agentMarks: agentMarks,
      settingsEnvironment: settings, portForward: portForward
    )
    await runtime.register([fixture])
    let (ports, continuation) = AsyncStream.makeStream(of: Int.self)
    let task = Task {
      defer { continuation.finish() }
      try await runtime.run { port in continuation.yield(port) }
    }
    var iterator = ports.makeAsyncIterator()
    guard let port = await iterator.next() else { throw TimeoutError() }
    return TestHost(runtime: runtime, fixture: fixture, port: port, task: task, home: home)
  }

  func addIdentifiedSession(
    _ native: String,
    agent: AgentKind = .claude,
    id: String = "auth",
    screen: String? = nil
  ) async {
    var row = FixtureDemo.auth(source: fixture.id, now: Date()).session
    row.id = id
    row.agent = agent.rawValue
    row.agentSessionID = native
    await fixture.add(row, screen: screen)
    await runtime.registry.refresh(sourceID: fixture.id)
  }

  func stop() async {
    await runtime.shutdown()
    task.cancel()
    _ = await task.result
  }

  /// Pairs a device through `POST /v1/pair` and returns (deviceId, token).
  func pairDevice(name: String = "Test iPhone") async throws -> PairResponse {
    let (code, _) = try await runtime.devices.createPairingCode()
    let (data, response) = try await post(
      "/v1/pair",
      body: WireCoding.wireEncoder().encode(PairRequest(code: code, deviceName: name))
    )
    guard response.statusCode == 200 else { throw TimeoutError() }
    return try WireCoding.decoder().decode(PairResponse.self, from: data)
  }

  /// How long a hook post waits for the host's reply. The socket read returns as soon as the host answers, and a
  /// timed-out read surfaces as `timedOut`. Under a full package run on a loaded machine a 10 s read ran out
  /// before the host's handler was scheduled, so hook posts get a generous but bounded deadline. Tests that check
  /// how quickly a hook is answered measure that themselves.
  static let hookReplyDeadline = 60

  func post(_ path: String, body: Data, headers: [String: String] = [:], timeout: TimeInterval = 10) async throws
    -> (Data, HTTPURLResponse)
  {
    if path.hasPrefix("/hooks/") {
      let reply = try await HookSocket.post(
        socketPath: HookSocket.address(directory: runtime.config.dataDirectory).path,
        path: path,
        headers: headers,
        body: body,
        timeout: max(Int(timeout), Self.hookReplyDeadline)
      )
      guard let response = HTTPURLResponse(url: base, statusCode: reply.status, httpVersion: nil, headerFields: nil)
      else { throw TimeoutError() }
      return (reply.body, response)
    }
    var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (name, value) in headers {
      request.setValue(value, forHTTPHeaderField: name)
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw TimeoutError() }
    return (data, http)
  }

  func get(_ path: String, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
    var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 10)
    for (name, value) in headers {
      request.setValue(value, forHTTPHeaderField: name)
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw TimeoutError() }
    return (data, http)
  }

  func connect(token: String?, headers: [String: String] = [:]) -> WSClient {
    var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/v1/ws") ?? URL(fileURLWithPath: "/"))
    if let token {
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    for (name, value) in headers {
      request.setValue(value, forHTTPHeaderField: name)
    }
    return WSClient(request: request)
  }
}

/// A protocol-v1 test client (`URLSessionWebSocketTask` on macOS, `LinuxWSConnection` on Linux).
struct WSClient {
  #if os(Linux)
    let connection: LinuxWSConnection

    init(request: URLRequest) {
      connection = LinuxWSConnection(request: request)
    }

    func send(_ frame: ClientFrame) async throws {
      let data = try WireCoding.wireEncoder().encode(frame)
      try await connection.sendText(String(bytes: data, encoding: .utf8) ?? "")
    }

    func sendRaw(_ text: String) async throws {
      try await connection.sendText(text)
    }

    var closeCodeRaw: Int {
      Int(connection.closeCode)
    }

    var upgradeStatusCode: Int? {
      connection.upgradeStatusCode
    }

    func hello(deviceId: String, lastSeq: UInt64? = nil) async throws {
      try await send(.hello(Hello(deviceId: deviceId, lastSeq: lastSeq)))
    }

    func receive(timeout: Duration = .seconds(5)) async throws -> ServerFrame {
      let text = try await connection.receiveText(timeout: timeout)
      return try WireCoding.decoder().decode(ServerFrame.self, from: Data(text.utf8))
    }

    func expectServerClose(checkFrame: (ServerFrame) -> Void = { _ in }) async {
      let deadline = ContinuousClock.now + .seconds(5)
      do {
        while ContinuousClock.now < deadline {
          let frame = try await receive(timeout: deadline - ContinuousClock.now)
          checkFrame(frame)
        }
      } catch {}
      #expect(connection.closeCode == 1008 || connection.closeCode == 1000)
    }

    func close() {
      connection.close()
    }
  #else
    let task: URLSessionWebSocketTask

    init(request: URLRequest) {
      self.init(task: URLSession.shared.webSocketTask(with: request))
    }

    init(task: URLSessionWebSocketTask) {
      self.task = task
      task.maximumMessageSize = WireLimits.maxFrameBytes
      task.resume()
    }

    func send(_ frame: ClientFrame) async throws {
      let data = try WireCoding.wireEncoder().encode(frame)
      try await task.send(.string(String(bytes: data, encoding: .utf8) ?? ""))
    }

    func sendRaw(_ text: String) async throws {
      try await task.send(.string(text))
    }

    var closeCodeRaw: Int {
      task.closeCode.rawValue
    }

    var upgradeStatusCode: Int? {
      (task.response as? HTTPURLResponse)?.statusCode
    }

    func hello(deviceId: String, lastSeq: UInt64? = nil) async throws {
      try await send(.hello(Hello(deviceId: deviceId, lastSeq: lastSeq)))
    }

    /// The next frame, or `TimeoutError` after `timeout` (the socket is cancelled then).
    func receive(timeout: Duration = .seconds(5)) async throws -> ServerFrame {
      let task = task
      let deadline = ContinuousClock.now + timeout
      let watchdog = Task {
        try await Task.sleep(until: deadline, clock: .continuous)
        task.cancel(with: .goingAway, reason: nil)
      }
      defer { watchdog.cancel() }
      let message: URLSessionWebSocketTask.Message
      do {
        message = try await task.receive()
      } catch where ContinuousClock.now >= deadline {
        // The watchdog's cancel fails the receive with "Socket is not connected", which reads like a dropped host.
        throw TimeoutError()
      }
      guard case let .string(text) = message else { throw TimeoutError() }
      return try WireCoding.decoder().decode(ServerFrame.self, from: Data(text.utf8))
    }

    /// Buffered frames may precede the server close. A receive watchdog expiring is a test failure.
    func expectServerClose(checkFrame: (ServerFrame) -> Void = { _ in }) async {
      let deadline = ContinuousClock.now + .seconds(5)
      do {
        while ContinuousClock.now < deadline {
          let frame = try await receive(timeout: deadline - ContinuousClock.now)
          checkFrame(frame)
        }
      } catch {}
      #expect(task.closeCode == .policyViolation || task.closeCode == .normalClosure)
    }

    func close() {
      task.cancel(with: .normalClosure, reason: nil)
    }
  #endif

  /// Skips frames until one matches.
  func receive<T>(
    timeout: Duration = .seconds(5),
    matching: (ServerFrame) -> T?
  ) async throws -> T {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      let frame = try await receive(timeout: deadline - ContinuousClock.now)
      if let value = matching(frame) {
        return value
      }
    }
    throw TimeoutError()
  }

  /// Collects frames until `done` holds for everything received so far (frames may interleave).
  func receive(timeout: Duration = .seconds(5), until done: ([ServerFrame]) -> Bool) async throws -> [ServerFrame] {
    let deadline = ContinuousClock.now + timeout
    var frames: [ServerFrame] = []
    while !done(frames) {
      guard ContinuousClock.now < deadline else { throw TimeoutError() }
      try await frames.append(receive(timeout: deadline - ContinuousClock.now))
    }
    return frames
  }
}

/// Accessors that keep test predicates short.
extension ServerFrame {
  var updatedSession: SessionSummary? {
    guard case let .sessionUpdated(_, session) = self else { return nil }
    return session
  }

  var appendedEntries: [TranscriptEntry]? {
    guard case let .transcript(_, entries, false) = self else { return nil }
    return entries
  }

  var screenSnapshot: ScreenSnapshot? {
    guard case let .screen(snapshot) = self else { return nil }
    return snapshot
  }

  var pongNonce: UInt64? {
    guard case let .pong(nonce) = self else { return nil }
    return nonce
  }

  /// `.some(error)` for the write result of `requestId`, nil for any other frame.
  func writeResult(_ requestId: String) -> WireError?? {
    guard case let .writeResult(id, error) = self, id == requestId else { return nil }
    return .some(error)
  }
}
