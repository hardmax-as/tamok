#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import NIOCore
import NIOPosix
import Synchronization
@testable import TamokHost
import Testing

private final class MemoryTrimTestBundle: NSObject {}

/// The host gives free allocator pages back after startup and when it goes idle, runs its servers on two SwiftNIO
/// threads, and keeps its own allocator settings from every process it starts.
@Suite(.timeLimit(.minutes(4)))
struct HostMemoryTrimTests {
  private static let timing = HostMemoryTrim.Timing(
    startupDelay: .seconds(4), idleDelay: .seconds(5), minimumInterval: .seconds(60)
  )

  // MARK: Trims

  @Test func startupTrimsOnceAfterItsDelay() async throws {
    let harness = Self.makeTrim()
    let (trim, clock, reliefs) = (harness.trim, harness.clock, harness.reliefs)
    await trim.serverStarted()
    await trim.serverStarted()
    try await eventually { clock.sleepers(dueIn: .seconds(4)) == 1 }
    clock.advance(by: .seconds(3))
    try await Task.sleep(for: .milliseconds(50))
    #expect(reliefs.total == 0)
    clock.advance(by: .seconds(1))
    try await eventually { reliefs.total == 1 }
    clock.advance(by: .seconds(600))
    try await Task.sleep(for: .milliseconds(50))
    #expect(reliefs.total == 1)
    #expect(await trim.trims == 1)
  }

  @Test func theLastClientLeavingTrimsNoSoonerThanTheMinimumInterval() async throws {
    let harness = Self.makeTrim()
    let (trim, clock, reliefs) = (harness.trim, harness.clock, harness.reliefs)
    await trim.serverStarted()
    try await eventually { clock.sleepers(dueIn: .seconds(4)) == 1 }
    clock.advance(by: .seconds(4))
    try await eventually { reliefs.total == 1 }

    // A client comes and goes six seconds later: the next trim waits for 60 s after the first, not 5 s.
    clock.advance(by: .seconds(6))
    await trim.clientsChanged(1)
    await trim.clientsChanged(0)
    try await eventually { clock.sleepers(dueIn: .seconds(54)) == 1 }
    clock.advance(by: .seconds(53))
    try await Task.sleep(for: .milliseconds(50))
    #expect(reliefs.total == 1)
    clock.advance(by: .seconds(1))
    try await eventually { reliefs.total == 2 }

    // Long after that, leaving again trims after the idle delay alone.
    clock.advance(by: .seconds(300))
    await trim.clientsChanged(1)
    await trim.clientsChanged(0)
    try await eventually { clock.sleepers(dueIn: .seconds(5)) == 1 }
    clock.advance(by: .seconds(5))
    try await eventually { reliefs.total == 3 }
  }

  @Test func aClientConnectingCancelsThePendingIdleTrim() async throws {
    let harness = Self.makeTrim()
    let (trim, clock, reliefs) = (harness.trim, harness.clock, harness.reliefs)
    await trim.clientsChanged(0)
    try await eventually { clock.sleepers(dueIn: .seconds(5)) == 1 }
    await trim.clientsChanged(1)
    try await eventually { clock.sleepers(dueIn: .seconds(5)) == 0 }
    clock.advance(by: .seconds(120))
    try await Task.sleep(for: .milliseconds(50))
    #expect(reliefs.total == 0)

    // Idle again: a new trim is scheduled and runs.
    await trim.clientsChanged(0)
    try await eventually { clock.sleepers(dueIn: .seconds(5)) == 1 }
    clock.advance(by: .seconds(5))
    try await eventually { reliefs.total == 1 }
  }

  @Test func repeatedIdleNotificationsShareOneTrim() async throws {
    let harness = Self.makeTrim()
    let (trim, clock, reliefs) = (harness.trim, harness.clock, harness.reliefs)
    for _ in 0 ..< 5 {
      await trim.clientsChanged(0)
    }
    try await eventually { clock.sleepers(dueIn: .seconds(5)) == 1 }
    clock.advance(by: .seconds(5))
    try await eventually { reliefs.total == 1 }
    clock.advance(by: .seconds(120))
    try await Task.sleep(for: .milliseconds(50))
    #expect(reliefs.total == 1)
  }

  @Test func stopCancelsPendingTrimsAndSchedulesNoMore() async throws {
    let harness = Self.makeTrim()
    let (trim, clock, reliefs) = (harness.trim, harness.clock, harness.reliefs)
    await trim.serverStarted()
    await trim.clientsChanged(0)
    try await eventually { clock.sleepers(dueIn: .seconds(4)) == 1 && clock.sleepers(dueIn: .seconds(5)) == 1 }
    await trim.stop()
    try await eventually { clock.sleepers(dueIn: .seconds(4)) == 0 && clock.sleepers(dueIn: .seconds(5)) == 0 }
    await trim.clientsChanged(0)
    clock.advance(by: .seconds(600))
    try await Task.sleep(for: .milliseconds(50))
    #expect(reliefs.total == 0)
  }

  /// The real relief, called while other tasks allocate: it frees nothing in use and is a no-op without Darwin.
  @Test func relievingTheSystemAllocatorIsSafeWhileAllocating() async {
    let released = await withTaskGroup(of: Int.self) { group in
      for index in 0 ..< 8 {
        group.addTask {
          if index.isMultiple(of: 2) {
            return HostMemoryTrim.relieveSystemAllocator()
          }
          var total = 0
          for size in 1 ... 2000 {
            let bytes = [UInt8](repeating: UInt8(truncatingIfNeeded: size), count: size * 64)
            total &+= Int(bytes[bytes.count - 1])
          }
          return total >= 0 ? 0 : -1
        }
      }
      return await group.reduce(into: [Int]()) { $0.append($1) }
    }
    #expect(released.allSatisfy { $0 >= 0 })
    #if !canImport(Darwin)
      #expect(HostMemoryTrim.relieveSystemAllocator() == 0)
    #endif
  }

  // MARK: Event loops

  @Test func serveRunsOnTwoEventLoopThreadsThatStopWithIt() async throws {
    #expect(HostServer.eventLoopThreads == 2)
    let stopped = StoppedLoops()
    let loops = try await HostServer.withEventLoops { group in
      stopped.watch(group)
      return Array(group.makeIterator()).count
    }
    #expect(loops == 2)
    #expect(stopped.all(of: 2))
  }

  @Test func eventLoopsStopWhenServeThrows() async throws {
    struct Failure: Error {}
    let stopped = StoppedLoops()
    await #expect(throws: Failure.self) {
      try await HostServer.withEventLoops { group in
        stopped.watch(group)
        throw Failure()
      }
    }
    #expect(stopped.all(of: 2))
  }

  #if os(macOS)
    /// A real `serve --fixtures` process: its client and hook servers share two SwiftNIO threads, not one per core.
    @Test func aServingHostHasExactlyTwoEventLoopThreads() async throws {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let log = directory.appending(path: "host.log")
      try Data().write(to: log)
      let output = try FileHandle(forWritingTo: log)
      let host = Process()
      host.executableURL = Self.binary
      host.currentDirectoryURL = directory
      host.arguments = ["serve", "--fixtures", "--port", "0"]
      host.environment = [
        "PATH": "/usr/bin:/bin", "HOME": directory.path, "TAMOK_DATA_DIR": directory.path,
        "TAMOK_FIXTURE_PAIRING_CODE": FixtureModeTests.code,
      ]
      host.standardError = output
      host.standardOutput = FileHandle.nullDevice
      try host.run()
      try? output.close()
      defer {
        if host.isRunning {
          host.terminate()
          host.waitUntilExit()
        }
      }
      try await eventually(timeout: .seconds(90)) {
        try String(contentsOf: log, encoding: .utf8).contains("listening on http://127.0.0.1:")
      }
      let names = Self.threadNames(host.processIdentifier)
      // Hummingbird's default would be `NIO-SGLTN-*`, one per core.
      #expect(names.count { $0.hasPrefix("NIO-") } == HostServer.eventLoopThreads, "\(names)")
      #expect(!names.contains { $0.hasPrefix("NIO-SGLTN-") }, "\(names)")
    }

    /// Names of `pid`'s threads (same user only).
    private static func threadNames(_ pid: pid_t) -> [String] {
      var handles = [UInt64](repeating: 0, count: 512)
      let bytes = handles.withUnsafeMutableBytes {
        proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, $0.baseAddress, Int32($0.count))
      }
      guard bytes > 0 else { return [] }
      return handles.prefix(Int(bytes) / MemoryLayout<UInt64>.size).compactMap { handle in
        var info = proc_threadinfo()
        let size = Int32(MemoryLayout<proc_threadinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTHREADINFO, handle, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pth_name) { raw in
          String(bytes: raw.prefix { $0 != 0 }, encoding: .utf8)
        }
      }
    }
  #endif

  // MARK: Allocator settings in child processes

  /// Through `main`: `tamok-host` started with its LaunchAgent's allocator setting runs the Tailscale CLI, which
  /// inherits the rest of the host's environment but not that setting.
  @Test func processesTheHostStartsDoNotInheritItsAllocatorSettings() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try ServeRouteFile.write(ServeRoute(host: "mac.example.ts.net", port: 8443, target: 47800), to: directory)
    let seen = directory.appending(path: "tailscale-env.txt")
    let cli = directory.appending(path: "fake-tailscale")
    try Data("#!/bin/sh\n/usr/bin/env > '\(seen.path)'\necho '{}'\n".utf8).write(to: cli)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

    let host = Process()
    host.executableURL = Self.binary
    host.arguments = ["serve-route", "remove"]
    host.environment = [
      "PATH": "/usr/bin:/bin", "HOME": directory.path, "TAMOK_DATA_DIR": directory.path,
      "TAMOK_TAILSCALE_CLI": cli.path, "MallocSpaceEfficient": "1", "TAMOK_MEMORY_TRIM_MARKER": "kept",
    ]
    host.standardOutput = FileHandle.nullDevice
    host.standardError = FileHandle.nullDevice
    try host.run()
    host.waitUntilExit()

    let environment = try String(contentsOf: seen, encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(environment.contains("TAMOK_MEMORY_TRIM_MARKER=kept"))
    #expect(environment.contains("TAILSCALE_BE_CLI=1"))
    #expect(!environment.contains { $0.hasPrefix("MallocSpaceEfficient=") })
  }

  /// The runner every adapter and agent start uses (`ProcessCommandRunner`), with and without extra variables.
  @Test func commandsRunAfterRemovalStartWithoutTheHostsAllocatorSettings() async throws {
    let name = try #require(HostMemoryTrim.hostOnlyAllocatorVariables.first)
    setenv(name, "1", 1)
    HostMemoryTrim.removeHostOnlyAllocatorVariables()
    #expect(getenv(name) == nil)
    #expect(ProcessInfo.processInfo.environment[name] == nil)

    let runner = ProcessCommandRunner()
    let inherited = try await runner.run(CommandRequest("/usr/bin/env", []))
    let extended = try await runner.run(
      CommandRequest("/usr/bin/env", [], environment: ["TAMOK_MEMORY_TRIM_EXTRA": "1"])
    )
    let outputs = [inherited, extended].map { String(bytes: $0.stdout, encoding: .utf8) ?? "" }
    #expect(inherited.status == 0 && extended.status == 0)
    #expect(outputs.allSatisfy { !$0.isEmpty && !$0.contains("\(name)=") })
    #expect(outputs[1].contains("TAMOK_MEMORY_TRIM_EXTRA=1"))
  }

  // MARK: Helpers

  private static func makeTrim() -> TrimHarness {
    let clock = LifecycleClock()
    let reliefs = ReliefCounter()
    return TrimHarness(
      trim: HostMemoryTrim(timing: timing, clock: clock) { reliefs.record() },
      clock: clock,
      reliefs: reliefs
    )
  }

  private static var binary: URL {
    let base = Bundle(for: MemoryTrimTestBundle.self).bundleURL
    let direct = base.appending(path: "tamok-host")
    if FileManager.default.isExecutableFile(atPath: direct.path) {
      return direct
    }
    return base.deletingLastPathComponent().appending(path: "tamok-host")
  }
}

/// A trim on a clock the test moves, counting how often it asked for relief.
private struct TrimHarness {
  let trim: HostMemoryTrim
  let clock: LifecycleClock
  let reliefs: ReliefCounter
}

/// Puts a task due in an hour on every loop of a group. Only shutting the loops down ends those tasks early, and they
/// are watched before that, because a shut-down loop runs no callback registered later.
private final class StoppedLoops: Sendable {
  private let ended = Mutex(0)

  func watch(_ group: MultiThreadedEventLoopGroup) {
    for loop in group.makeIterator() {
      loop.scheduleTask(in: .hours(1)) {}.futureResult.whenFailure { _ in self.ended.withLock { $0 += 1 } }
    }
  }

  /// Shutdown fails pending tasks before it returns.
  func all(of loops: Int) -> Bool {
    ended.withLock { $0 } == loops
  }
}

/// Counts calls to the relief function a trim was given.
private final class ReliefCounter: Sendable {
  private let calls = Mutex(0)

  var total: Int {
    calls.withLock { $0 }
  }

  func record() -> Int {
    calls.withLock { $0 += 1 }
    return 0
  }
}
