#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Per-session CPU and memory on the real kernel (TAM-137). docs/versions/2026-12-04-process-usage-reads.md records
/// what these reads return on macOS.
@Suite(.timeLimit(.minutes(5)))
struct SessionResourceSourceTests {
  @Test func readsThisUsersProcessesButNotAnotherUsers() {
    guard case let .usage(_, _, memory) = ProcessUsage.read(getpid()) else {
      Issue.record("expected this process's usage")
      return
    }
    #expect(memory > 0)
    #expect(ProcessUsage.read(1) == .unreadable)
    #expect(ProcessUsage.table()[getpid()]?.parent == getppid())
  }

  /// A busy child accrues at least half a second of CPU between two samples, however loaded the Mac is.
  @Test func busyProcessShowsTheTimeItSpent() async throws {
    let busy = try spawn("while :; do :; done")
    defer { stop(busy) }
    let pid = busy.processIdentifier
    let source = SessionResourceSource(interval: .seconds(60)) { ["s": [pid]] }
    let before = ContinuousClock.now
    await source.sampleOnce()
    let cpuAtFirstSample = cpu(of: pid)
    try await eventually(timeout: .seconds(30)) { cpu(of: pid) >= cpuAtFirstSample + 500_000_000 }
    await source.sampleOnce()
    let elapsed = Double((ContinuousClock.now - before).components.seconds) + 1
    let usage = try #require(await source.latest?.sessions["s"])
    let percent = try #require(usage.cpuPercent)
    #expect(percent / 100 * elapsed >= 0.45 && percent <= 110, "\(percent)% over at most \(elapsed) s")
    #expect(usage.processes == 1 && usage.memoryBytes > 0 && usage.unreadable == 0)
  }

  /// The busy child starts after the first sample and is reaped before the second, so no sample sees it alive.
  @Test func childReapedBetweenSamplesStillCounts() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let mark = directory.appending(path: "done")
    let input = Pipe()
    // The parent then waits on its input, not in a child process, so stopping it leaves no orphan behind.
    let parent = try spawn(
      #"read go; /bin/sh -c 'i=0; while [ $i -lt 200000 ]; do i=$((i+1)); done'; : > "$1"; read done"#,
      arguments: [mark.path], input: input
    )
    defer { stop(parent) }
    let pid = parent.processIdentifier
    let source = SessionResourceSource(interval: .seconds(60)) { ["s": [pid]] }
    let before = ContinuousClock.now
    await source.sampleOnce()
    try input.fileHandleForWriting.write(contentsOf: Data("go\n".utf8))
    try await eventually(timeout: .seconds(30)) { FileManager.default.fileExists(atPath: mark.path) }
    await source.sampleOnce()
    let elapsed = (ContinuousClock.now - before) / .seconds(1)
    guard case let .usage(_, reaped, _) = ProcessUsage.read(pid) else {
      Issue.record("expected the parent's usage")
      return
    }
    let percent = try #require(await source.latest?.sessions["s"]?.cpuPercent)
    #expect(reaped > 100_000_000)
    #expect(percent / 100 * elapsed >= 0.9 * Double(reaped) / 1e9, "\(percent)% over \(elapsed) s, reaped \(reaped) ns")
  }

  @Test func samplesOnlyWhileSubscribed() async {
    let source = SessionResourceSource(interval: .milliseconds(50)) { ["self": [getpid()]] }
    let subscription = await source.subscribe()
    var samples = subscription.stream.makeAsyncIterator()
    let first = await samples.next()
    #expect(first?.sessions["self"]?.processes ?? 0 >= 1)
    await source.unsubscribe(subscription.id)
    #expect(await source.latest == nil)
    #expect(await samples.next() == nil)
  }

  /// Real kernel inspection detects a live non-ephemeral loopback TCP `LISTEN` socket in this process (`TAM-245`),
  /// while filtering out OS-assigned ephemeral ports (`>= 49152`).
  @Test func detectsRealLoopbackListeningPortViaLibproc() async throws {
    let devSocket = try Self.bindLoopbackListener(ephemeral: false)
    defer { _ = PlatformC.close(devSocket.fd) }

    let source = SessionResourceSource(interval: .seconds(60)) { ["self": [getpid()]] }
    await source.sampleOnce()
    let ports = await source.latest?.sessions["self"]?.listeningPorts ?? []
    #expect(ports.contains { $0.port == devSocket.port && $0.host == "127.0.0.1" && $0.pid == getpid() })

    let ephemeralSocket = try Self.bindLoopbackListener(ephemeral: true)
    defer { _ = PlatformC.close(ephemeralSocket.fd) }
    let raw = ListeningPortScanner.listeningPorts(for: getpid(), filterDevServers: false)
    #expect(raw.contains { $0.port == ephemeralSocket.port && $0.host == "127.0.0.1" })
    if ephemeralSocket.port >= ListeningPortScanner.ephemeralPortStart {
      let filtered = ListeningPortScanner.listeningPorts(for: getpid())
      #expect(!filtered.contains { $0.port == ephemeralSocket.port })
    }
  }

  private static func bindLoopbackListener(ephemeral: Bool) throws -> (fd: Int32, port: Int) {
    let candidates: [UInt16] = ephemeral ? [0] : (0 ..< 64).map { _ in UInt16.random(in: 31000 ... 48000) }
    for candidate in candidates {
      let fd = socket(AF_INET, PlatformSocket.stream, 0)
      guard fd >= 0 else { continue }
      var reuse: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
      var addr = sockaddr_in()
      #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
      #endif
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
      addr.sin_port = candidate.bigEndian
      let bound = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.stride))
        }
      }
      guard bound == 0, listen(fd, 4) == 0 else {
        _ = PlatformC.close(fd)
        continue
      }
      var assigned = sockaddr_in()
      var assignedLen = socklen_t(MemoryLayout<sockaddr_in>.stride)
      let gotName = withUnsafeMutablePointer(to: &assigned) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          getsockname(fd, $0, &assignedLen)
        }
      }
      guard gotName == 0 else {
        _ = PlatformC.close(fd)
        continue
      }
      let port = Int(UInt16(bigEndian: assigned.sin_port))
      if port > 0 {
        return (fd, port)
      }
      _ = PlatformC.close(fd)
    }
    throw SourceError.commandFailed("could not bind test loopback port")
  }

  private func spawn(_ script: String, arguments: [String] = [], input: Pipe? = nil) throws -> Process {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", script, "fixture"] + arguments
    process.standardInput = input ?? FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
  }

  /// SIGKILL, so a busy loop never outlives its test. `stopFixture` waits without `waitUntilExit()`, which can stay in
  /// its run loop after the child was reaped and hold the test past its time limit.
  private func stop(_ process: Process) {
    if process.isRunning {
      kill(process.processIdentifier, SIGKILL)
    }
    stopFixture(process)
  }

  private func cpu(of pid: pid_t) -> UInt64 {
    guard case let .usage(own, _, _) = ProcessUsage.read(pid) else { return 0 }
    return own
  }
}

/// Where each source says a session's process tree starts.
@Suite(.timeLimit(.minutes(5)))
struct ProcessRootTests {
  @Test func registryKeysRootsByWireIDAndOnlyForListedSessions() async {
    let registry = SessionRegistry()
    await registry.register(RootsSource())
    await registry.refreshAll()
    #expect(await registry.processRoots() == ["roots:a": [11], "roots:c": [12]])
  }

  @Test func zmxRootIsTheSessionsDaemonWhenTheTableShowsOne() async throws {
    let table = """
    9001 1 /opt/zmx/zmx attach supa-claude /bin/zsh
    10001 9001 /usr/bin/login -flp example /bin/zsh
    20001 10001 -zsh
    30001 20001 claude
    9002 1 /usr/local/bin/other-daemon
    10002 9002 /usr/bin/login -flp example /bin/zsh
    20002 10002 -zsh
    30002 20002 codex
    """
    let world = try ZmxSourceTests.makeWorld { request in
      request.executable == "/bin/ps" && request.arguments.first == "-axo" ? .ok(table) : nil
    }
    _ = try await world.source.discover()
    let roots = await world.source.processRoots()
    #expect(roots.first { $0.key.hasPrefix("zmx:supa-claude~") }?.value == [9001])
    #expect(roots.first { $0.key.hasPrefix("zmx:supa-codex~") }?.value == [10002])
    #expect(ZmxSource.isDaemon("zmx run name") && !ZmxSource.isDaemon("/usr/bin/zmxd attach"))
  }

  /// The keeper serves its session's shell tree, so the process holding the session's socket is the root. Here the
  /// test process plays the keeper.
  @Test func keeperRootIsTheProcessServingTheSessionSocket() async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "build")
    try SecureFile.ensureDirectory(directory)
    let listener = try keeperListener(directory.appending(path: "keeper.v1"))
    let source = KeeperSource(path: root.path)
    _ = await source.discover()
    let watch = try acceptKeeperTestPeer(listener)
    try watch.write(contentsOf: Data("screen-v1\nworking\t\t\t\t\tbuilding\n".utf8))
    let follow = Task { for await _ in source.changes() {} }
    defer { follow.cancel() }
    try await eventually { await source.discover().count == 1 }
    #expect(await source.processRoots() == ["build": [getpid()]])
  }

  @Test func connectionGetsResourcesOnlyWhenItsHelloAsks() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let resources = host.runtime.server.resources

    let plain = host.connect(token: device.token)
    try await plain.send(.hello(Hello(deviceId: device.deviceId, lastSeq: nil)))
    _ = try await plain.receive { frame -> Bool? in
      if case .hostStatus = frame {
        return true
      }
      return nil
    }
    #expect(await resources.latest == nil)

    let asking = host.connect(token: device.token)
    var hello = Hello(deviceId: device.deviceId, lastSeq: nil)
    hello.wantsResources = true
    try await asking.send(.hello(hello))
    let sample: SessionResources = try await asking.receive { frame in
      if case let .sessionResources(value) = frame {
        return value
      }
      return nil
    }
    // Only the docs fixture has a process root: the fixture host itself.
    #expect(Set(sample.sessions.keys) == ["fixture:docs"])
    let docs = try #require(sample.sessions["fixture:docs"])
    #expect(docs.memoryBytes > 0)
    #expect(docs.cpuPercent == nil)
    asking.close()
    try await eventually(timeout: .seconds(10)) { await resources.latest == nil }
    plain.close()
  }
}

/// Lists "a" and "roots:c" and knows roots for those and for two sessions it does not list.
private actor RootsSource: SessionSource {
  let id = "roots"
  let writeRefusal: String? = nil

  func discover() -> [SessionSummary] {
    ["a", "roots:c"].map {
      SessionSummary(
        id: $0, title: $0, agent: "terminal", source: id, cwd: nil, state: .unknown, statusSource: .programStatus,
        updatedAt: Date(), preview: nil
      )
    }
  }

  func processRoots() async -> [String: [Int32]] {
    ["a": [11], "roots:c": [12], "b": [13], "d": []]
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { _ in }
  }

  func transcript(sessionID _: String, limit _: Int) throws -> [TranscriptEntry] {
    throw SourceError.notSupported
  }

  func screen(sessionID _: String) throws -> ScreenSnapshot? {
    throw SourceError.notSupported
  }

  func send(text _: String, sessionID _: String) throws {
    throw SourceError.notSupported
  }

  func send(key _: TerminalKey, sessionID _: String) throws {
    throw SourceError.notSupported
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) throws {
    throw SourceError.notSupported
  }
}
