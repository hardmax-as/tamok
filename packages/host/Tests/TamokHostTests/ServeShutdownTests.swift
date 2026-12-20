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

private final class ShutdownTestBundle: NSObject {}

/// TAM-169: `serve` ends within `ServeShutdown.bound` on SIGTERM, whatever its clients hold open.
@Suite(.timeLimit(.minutes(4)))
struct ServeShutdownTests {
  /// A real `serve --fixtures` process with a paired client, a held permission hook and a connection that never
  /// sends a request. Before TAM-169 that connection alone kept the process running after SIGTERM until it was
  /// killed, because the server waited for its first request head.
  @Test func sigtermStopsAFixtureHostWithAClientAHeldHookAndASilentConnection() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (host, log) = try startHost(in: directory)
    defer { Self.kill(host) }
    try await eventually(timeout: .seconds(90)) { try listeningPort(log) != nil }
    let port = try #require(try listeningPort(log))

    // Opened first, so the server has long accepted it when the signal comes.
    let silent = try connectSilently(port: port)
    defer { close(silent) }
    let client = try await connectClient(port: port)
    // An audited write, so the audit log has an intent and an outcome to keep.
    try await client.send(.sendText(requestId: "w1", sessionId: "fixture:docs", text: "synthetic text"))
    let written = try await client.receive(timeout: .seconds(30)) { $0.writeResult("w1") }
    #expect(written == nil)

    // A permission hook through the host's own forwarder, the only peer the hook socket trusts. It is held
    // because a client is connected.
    let hook = try startHook(socket: HookSocket.address(directory: directory).path)
    defer { Self.kill(hook.process) }
    let advisory = try await client.receive(timeout: .seconds(30)) { frame in
      frame.updatedSession.flatMap { $0.id == "hook:abc123" && $0.state == .needsYou(reason: .permission) ? $0 : nil }
    }
    #expect(advisory.pendingPermission == nil && !advisory.capabilities.contains(.answerPermission))
    #expect(hook.process.isRunning)

    let started = ContinuousClock.now
    PlatformC.kill(host.processIdentifier, SIGTERM)
    try await eventually(timeout: .seconds(15)) { !host.isRunning }
    let elapsed = ContinuousClock.now - started
    #expect(elapsed < ServeShutdown.bound + .seconds(2), "exit took \(elapsed)")
    #expect(host.terminationReason == .exit && host.terminationStatus == 0)
    let text = try String(contentsOf: log, encoding: .utf8)
    #expect(text.contains("tamok-host: SIGTERM received; stopping"))
    #expect(text.contains("tamok-host: stopped after"), "stopped by its own steps, not the watchdog")

    // The client was told the host is going away.
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
      guard await (try? client.receive(timeout: deadline - .now)) != nil else { break }
    }
    #expect(client.closeCodeRaw == 1001)

    // The hold was released with no decision: the agent's own prompt takes over.
    try await eventually(timeout: .seconds(10)) { !hook.process.isRunning }
    #expect(hook.process.terminationStatus == 0)
    #expect(hook.output.fileHandleForReading.readDataToEndOfFile().isEmpty)

    try expectCompleteAudit(in: directory)
    #expect(!FileManager.default.fileExists(atPath: HookSocket.address(directory: directory).path))
  }

  @Test func theWatchdogSettlesAndExitsWhenStoppingHangs() async throws {
    let record = ExitRecord()
    let shutdown = ServeShutdown(bound: .milliseconds(200), log: { _ in }, exit: record.exit)
    shutdown.begin("SIGTERM", settle: record.settle) {
      // Ignores cancellation and outlives the bound, like a server waiting for a silent client.
      await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { continuation.resume() }
      }
    }
    try await eventually(timeout: .seconds(5)) { record.events == ["settle", "exit 1"] }
    shutdown.begin("SIGTERM", settle: record.settle) {}
    try await Task.sleep(for: .milliseconds(300))
    #expect(record.events == ["settle", "exit 1"])
  }

  @Test func aStopThatFinishesSettlesAndExitsOnceWithZero() async throws {
    let record = ExitRecord()
    let shutdown = ServeShutdown(bound: .milliseconds(300), log: { _ in }, exit: record.exit)
    shutdown.begin("SIGINT", settle: record.settle) {}
    try await eventually(timeout: .seconds(5)) { record.events == ["settle", "exit 0"] }
    try await Task.sleep(for: .milliseconds(500)) // past the watchdog
    #expect(record.events == ["settle", "exit 0"])
  }

  @Test func finishesNeverWaitsForWorkThatIgnoresCancellation() async {
    let started = ContinuousClock.now
    let finished = await finishes(within: .milliseconds(100)) {
      await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { continuation.resume() }
      }
    }
    #expect(!finished)
    #expect(ContinuousClock.now - started < .seconds(1.5))
    let quick = await finishes(within: .seconds(5)) {}
    #expect(quick)
  }

  @Test func listenersCloseOnceAndALateListenerClosesAtOnce() {
    let listeners = ServerListeners()
    let closed = Mutex<[String]>([])
    listeners.listening { closed.withLock { $0.append("client") } }
    listeners.whenStopped { closed.withLock { $0.append("unlink") } }
    #expect(closed.withLock { $0 }.isEmpty && !listeners.isStopped)
    listeners.stop()
    listeners.stop()
    listeners.listening { closed.withLock { $0.append("late") } }
    #expect(closed.withLock { $0 } == ["client", "unlink", "late"])
  }

  @Test func settleWaitsForQueuedAuditWrites() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let audit = AuditLog(directory: directory)
    let entry = AuditEntry(time: Date(), deviceId: "d", sessionId: "s", kind: .sendText, byteCount: 1, result: "ok")
    let writes = (0 ..< 50).map { _ in Task { await audit.recordOutcome(entry) } }
    try await Task.sleep(for: .milliseconds(10)) // The writes are queued on the log, some still running.
    #expect(audit.settle(within: .seconds(10)))
    for write in writes {
      await write.value
    }
    #expect(await audit.outcomes().count == 50)
  }

  // MARK: Helpers

  /// A paired client that has said hello and received its snapshot.
  private func connectClient(port: Int) async throws -> WSClient {
    let pair = try await pairDevice(port: port)
    let wsURL = try #require(URL(string: "ws://127.0.0.1:\(port)/v1/ws"))
    var request = URLRequest(url: wsURL)
    request.setValue("Bearer \(pair.token)", forHTTPHeaderField: "Authorization")
    let client = WSClient(request: request)
    try await client.hello(deviceId: pair.deviceId)
    _ = try await client.receive(timeout: .seconds(30)) { frame -> Bool? in
      if case .snapshot = frame {
        true
      } else {
        nil
      }
    }
    return client
  }

  /// Every audit line is complete, and the text write has both its intent and its outcome.
  private func expectCompleteAudit(in directory: URL) throws {
    let audit = try Data(contentsOf: directory.appending(path: "audit.jsonl"))
    #expect(audit.last == 0x0A)
    let lines = audit.split(separator: 0x0A)
    let entries = lines.compactMap { try? WireCoding.decoder().decode(AuditEntry.self, from: Data($0)) }
    #expect(entries.count == lines.count)
    let texts = entries.filter { $0.kind == .sendText }
    #expect(texts.map(\.result).contains(AuditEntry.requested))
    #expect(texts.contains { $0.result != AuditEntry.requested })
  }

  private func startHost(in directory: URL) throws -> (Process, URL) {
    let log = directory.appending(path: "host.log")
    try Data().write(to: log)
    let output = try FileHandle(forWritingTo: log)
    defer { try? output.close() }
    let child = Process()
    child.executableURL = Self.binary
    child.currentDirectoryURL = directory
    child.arguments = ["serve", "--fixtures", "--port", "0"]
    child.environment = [
      "PATH": "/usr/bin:/bin",
      "HOME": directory.path,
      "TAMOK_DATA_DIR": directory.path,
      "TAMOK_FIXTURE_PAIRING_CODE": FixtureModeTests.code,
      "TAMOK_FIXTURE_PREVIEW_KEYCHAIN": directory.appending(path: "unavailable.keychain").path,
    ]
    child.standardError = output
    child.standardOutput = FileHandle.nullDevice
    try child.run()
    return (child, log)
  }

  private func startHook(socket: String) throws -> (process: Process, output: Pipe) {
    let child = Process()
    child.executableURL = Self.binary
    child.arguments = ["hook", "claude", "PermissionRequest", "--socket", socket]
    child.environment = ["PATH": "/usr/bin:/bin"]
    let input = Pipe()
    let output = Pipe()
    child.standardInput = input
    child.standardOutput = output
    child.standardError = FileHandle.nullDevice
    try child.run()
    try input.fileHandleForWriting.write(contentsOf: hookFixture("permission-request-bash"))
    try input.fileHandleForWriting.close()
    return (child, output)
  }

  private func pairDevice(port: Int) async throws -> PairResponse {
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/pair"))
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try FixtureModeTests.pairBody(name: "Shutdown test")
    let (data, response) = try await URLSession.shared.data(for: request)
    try #require((response as? HTTPURLResponse)?.statusCode == 200)
    return try WireCoding.decoder().decode(PairResponse.self, from: data)
  }

  /// A loopback TCP connection that sends nothing.
  private func connectSilently(port: Int) throws -> Int32 {
    let socket = PlatformC.socket(AF_INET, PlatformSocket.stream, 0)
    try #require(socket >= 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(port).bigEndian)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    try #require(connected == 0)
    return socket
  }

  private func listeningPort(_ log: URL) throws -> Int? {
    let text = try String(contentsOf: log, encoding: .utf8)
    return text.firstMatch(of: /listening on http:\/\/127\.0\.0\.1:(\d+) \(fixtures\)/).flatMap { Int($0.1) }
  }

  private static var binary: URL {
    let base = Bundle(for: ShutdownTestBundle.self).bundleURL
    let direct = base.appending(path: "tamok-host")
    if FileManager.default.isExecutableFile(atPath: direct.path) {
      return direct
    }
    return base.deletingLastPathComponent().appending(path: "tamok-host")
  }

  private static func kill(_ process: Process) {
    guard process.isRunning else { return }
    PlatformC.kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
  }
}

/// What `ServeShutdown` did, in order, with `exit` recorded instead of performed.
private final class ExitRecord: Sendable {
  private let log = Mutex<[String]>([])

  var events: [String] {
    log.withLock { $0 }
  }

  @Sendable func settle() {
    log.withLock { $0.append("settle") }
  }

  @Sendable func exit(_ code: Int32) {
    log.withLock { $0.append("exit \(code)") }
  }
}
