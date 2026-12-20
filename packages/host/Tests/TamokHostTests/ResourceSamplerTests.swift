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

/// The sums behind `ServerFrame.sessionResources` (TAM-137), on made-up process tables.
@Suite(.timeLimit(.minutes(5)))
struct ResourceSamplerTests {
  private static let second: UInt64 = 1_000_000_000
  private static let megabyte: UInt64 = 1 << 20

  /// A zmx-like session: daemon 100 → root-owned login 101 → shell 102 → agent 103. Process 200 is not the session's.
  private struct World {
    var nodes: [pid_t: ProcessNode] = [:]
    var readings: [pid_t: ProcessReading] = [:]
    var sampler = ResourceSampler()
    let start = ContinuousClock.now
    let epoch: UInt64 = 1_800_000_000_000_000
    var seconds = 0

    init() {
      add(100, parent: 1, cpu: 0, memory: 5 * megabyte)
      add(101, parent: 100, unreadable: true)
      add(102, parent: 101, cpu: 0, memory: 2 * megabyte)
      add(103, parent: 102, cpu: 0, memory: 300 * megabyte)
      add(200, parent: 1, cpu: 50 * second, memory: 900 * megabyte)
    }

    /// `born` is seconds after the epoch, so a process started between two samples counts from its start.
    mutating func add(
      _ pid: pid_t, parent: pid_t, born: Int = -60, cpu: UInt64 = 0, children: UInt64 = 0, memory: UInt64 = 0,
      unreadable: Bool = false, zombie: Bool = false
    ) {
      let start = UInt64(Int64(epoch) + Int64(born) * 1_000_000)
      nodes[pid] = ProcessNode(pid: pid, parent: parent, start: start, zombie: zombie)
      readings[pid] = unreadable ? .unreadable : .usage(cpu: cpu, children: children, memory: memory)
    }

    mutating func use(_ pid: pid_t, cpu: UInt64 = 0, children: UInt64 = 0) {
      guard case let .usage(own, reaped, memory) = readings[pid] else { return }
      readings[pid] = .usage(cpu: own + cpu, children: reaped + children, memory: memory)
    }

    mutating func sample(
      after elapsed: Int = 2, roots: [String: [pid_t]] = ["s": [100]]
    ) -> [String: SessionResourceUsage] {
      seconds += elapsed
      let readings = readings
      return sampler.sample(
        table: nodes, roots: roots, wall: epoch + UInt64(seconds) * 1_000_000,
        instant: start.advanced(by: .seconds(seconds)), read: { readings[$0] ?? .gone }
      )
    }
  }

  @Test func treeSumsFootprintAndCountsAnotherUsersProcess() {
    var world = World()
    let first = world.sample()
    #expect(first == ["s": SessionResourceUsage(
      cpuPercent: nil, memoryBytes: 307 * Self.megabyte, processes: 4, unreadable: 1
    )])
  }

  @Test func cpuIsTimeSpentOverTheInterval() {
    var world = World()
    _ = world.sample()
    world.use(103, cpu: Self.second)
    world.use(102, cpu: Self.second / 2)
    world.use(200, cpu: 10 * Self.second)
    #expect(world.sample(after: 2)["s"]?.cpuPercent == 75)
    world.use(103, cpu: 4 * Self.second)
    #expect(world.sample(after: 2)["s"]?.cpuPercent == 200)
  }

  /// A compiler that starts and exits between two samples is only visible as its parent's reaped-children time.
  @Test func childThatLivedBetweenSamplesCountsThroughItsParent() {
    var world = World()
    _ = world.sample()
    world.use(103, children: 3 * Self.second / 2)
    #expect(world.sample(after: 2)["s"]?.cpuPercent == 75)
  }

  /// A child a sample already counted adds only the time since then when its parent reaps it.
  @Test func childSeenAliveCountsOnceWhenReaped() {
    var world = World()
    world.add(104, parent: 103, cpu: 2 * Self.second)
    _ = world.sample()
    world.use(104, cpu: Self.second)
    #expect(world.sample(after: 2)["s"]?.cpuPercent == 50)
    // It exits after another 0.4 s and the agent reaps it: 3.4 s in total.
    world.nodes[104] = nil
    world.use(103, children: 34 * Self.second / 10)
    #expect(world.sample(after: 2)["s"]?.cpuPercent == 20)
  }

  @Test func zombieWaitsForItsParent() {
    var world = World()
    world.add(104, parent: 103, cpu: 2 * Self.second)
    _ = world.sample()
    world.add(104, parent: 103, zombie: true)
    #expect(world.sample(after: 2)["s"]?.processes == 4)
    world.nodes[104] = nil
    world.use(103, children: 3 * Self.second)
    #expect(world.sample(after: 2)["s"]?.cpuPercent == 50)
  }

  /// A new process on a reused pid has its own start time, so its whole time counts and the old one's is not
  /// subtracted from it.
  @Test func reusedPidCountsAsANewProcess() {
    var world = World()
    world.add(104, parent: 103, cpu: 5 * Self.second)
    _ = world.sample()
    // Born at 3 s, between the samples at 2 s and 4 s.
    world.add(104, parent: 103, born: 3, cpu: Self.second)
    world.use(103, children: 5 * Self.second)
    #expect(world.sample(after: 2)["s"]?.cpuPercent == 50)
  }

  @Test func aSessionsFirstSampleHasNoCPUFigure() {
    var world = World()
    world.add(300, parent: 1, cpu: 9 * Self.second, memory: Self.megabyte)
    _ = world.sample()
    let next = world.sample(roots: ["s": [100], "new": [300]])
    #expect(next["s"]?.cpuPercent == 0 && next["new"]?.cpuPercent == nil && next["new"]?.memoryBytes == Self.megabyte)
    #expect(world.sample(roots: ["s": [100], "new": [300]])["new"]?.cpuPercent == 0)
  }

  @Test func rootsAtPidOneOrBelowAndMissingRootsCountNothing() {
    var world = World()
    let usage = world.sample(roots: ["launchd": [1], "kernel": [0], "gone": [999]])
    #expect(usage.values.allSatisfy { $0.processes == 0 && $0.memoryBytes == 0 })
  }

  @Test func aTreeCountsAtMostTheProcessLimit() {
    var world = World()
    for pid in pid_t(1000) ..< pid_t(1000 + ResourceSampler.maxProcesses + 10) {
      world.add(pid, parent: 103)
    }
    #expect(world.sample()["s"]?.processes == ResourceSampler.maxProcesses)
  }

  @Test func samplerCollectsDeduplicatesAndCapsListeningPortsPerSession() {
    var world = World()
    let portsByPID: [pid_t: [ListeningPort]] = [
      102: [
        ListeningPort(port: 5173, host: "::1", processName: "vite", pid: 102),
        ListeningPort(port: 3000, host: "*", processName: nil, pid: 102),
        ListeningPort(port: 8080, host: "192.168.1.4", processName: "lan-only", pid: 102),
      ],
      103: [
        ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 103),
      ],
      200: [
        ListeningPort(port: 9999, host: "127.0.0.1", processName: "other-session", pid: 200),
      ],
    ]
    let sample = world.sampler.sample(
      table: world.nodes,
      roots: ["s": [100]],
      wall: world.epoch,
      instant: world.start,
      read: { world.readings[$0] ?? .gone },
      ports: { portsByPID[$0] ?? [] }
    )
    #expect(sample["s"]?.listeningPorts == [
      ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 103),
      ListeningPort(port: 5173, host: "::1", processName: "vite", pid: 102),
    ])

    // Sessions with no listening ports report nil so existing wire frames stay unchanged.
    let empty = world.sampler.sample(
      table: world.nodes,
      roots: ["s": [100]],
      wall: world.epoch + 2_000_000,
      instant: world.start.advanced(by: .seconds(2)),
      read: { world.readings[$0] ?? .gone },
      ports: { _ in [] }
    )
    #expect(empty["s"]?.listeningPorts == nil)
  }

  @Test func filtersEphemeralAndInternalAgentPortsWhileKeepingDevServers() {
    // Ephemeral / dynamic range (49152...65535) is always excluded, even for dev-server binaries.
    for port in [49152, 59162, 59163, 65535] {
      #expect(!ListeningPortScanner.isDevServerPort(port: port, processName: "agy"))
      #expect(!ListeningPortScanner.isDevServerPort(port: port, processName: "node"))
      #expect(!ListeningPortScanner.isDevServerPort(port: port, processName: nil))
    }

    // Internal coding agents, Tamok binaries, multiplexers, and language servers are excluded on every port.
    for binary in [
      "agy", "/usr/local/bin/agy", "CLAUDE", "claude-code", "codex", "gemini", "opencode",
      "tamok-host", "rosta", "zmx", "tmux", "herdr", "zellij", "rex", "rex-server",
      "language_server", "language_server_macos_arm", "language_server_linux_x64",
    ] {
      #expect(!ListeningPortScanner.isDevServerPort(port: 3000, processName: binary), "expected \(binary) filtered")
      #expect(!ListeningPortScanner.isDevServerPort(port: 8080, processName: binary), "expected \(binary) filtered")
    }

    // Real dev servers below 49152 pass cleanly.
    for (name, port) in [
      ("node", 3000), ("vite", 5173), ("python3", 8000), ("ruby", 3001),
      ("go", 8080), ("bun", 4321), ("cargo", 8081), ("swift", 9229),
      ("next-server", 3000), ("postgres", 5432), ("edge-cap", 49151),
    ] {
      #expect(ListeningPortScanner.isDevServerPort(port: port, processName: name), "expected \(name):\(port) allowed")
    }
    #expect(ListeningPortScanner.isDevServerPort(port: 3000, processName: nil))
  }

  @Test func linuxListeningPortsFiltersAgentAndEphemeralPortsFromProcTree() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let proc = temp.url.appending(path: "proc")
    let netDir = proc.appending(path: "net")
    try FileManager.default.createDirectory(at: netDir, withIntermediateDirectories: true)

    // PID 401: agy listening on :59162 (0xE71A) and :3000 (0x0BB8) — both must be filtered out.
    // PID 402: node listening on :3000 (0x0BB8) and :59163 (0xE71B) — :3000 passes, :59163 filtered.
    // PID 403: vite listening on :5173 (0x1435) over IPv6 loopback — :5173 passes.
    try Self.writeFakeProcPID(root: proc, pid: 401, comm: "agy", inodes: ["1001", "1002"])
    try Self.writeFakeProcPID(root: proc, pid: 402, comm: "node", inodes: ["2001", "2002"])
    try Self.writeFakeProcPID(root: proc, pid: 403, comm: "vite", inodes: ["3001"])

    let tcp = """
      sl local_address rem_address st tx_queue tr retrnsmt uid timeout inode
       0: 0100007F:E71A 00000000:0000 0A 00:00 00:00 0 501 0 1001
       1: 0100007F:0BB8 00000000:0000 0A 00:00 00:00 0 501 0 1002
       2: 0100007F:0BB8 00000000:0000 0A 00:00 00:00 0 501 0 2001
       3: 0100007F:E71B 00000000:0000 0A 00:00 00:00 0 501 0 2002
    """
    let tcp6 = """
      sl local_address rem_address st tx_queue tr retrnsmt uid timeout inode
       0: 00000000000000000000000001000000:1435 00000000000000000000000000000000:0000 0A 00:00 00:00 0 501 0 3001
    """
    try tcp.write(to: netDir.appending(path: "tcp"), atomically: true, encoding: .utf8)
    try tcp6.write(to: netDir.appending(path: "tcp6"), atomically: true, encoding: .utf8)

    #expect(LinuxProcessTable.listeningPorts(pid: 401, procRoot: proc.path).isEmpty)
    #expect(LinuxProcessTable.listeningPorts(pid: 401, procRoot: proc.path, filterDevServers: false).count == 2)

    let nodePorts = LinuxProcessTable.listeningPorts(pid: 402, procRoot: proc.path)
    #expect(nodePorts == [ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 402)])

    let vitePorts = LinuxProcessTable.listeningPorts(pid: 403, procRoot: proc.path)
    #expect(vitePorts == [ListeningPort(port: 5173, host: "::1", processName: "vite", pid: 403)])
  }

  private static func writeFakeProcPID(root: URL, pid: Int32, comm: String, inodes: [String]) throws {
    let pidDir = root.appending(path: "\(pid)")
    let fdDir = pidDir.appending(path: "fd")
    try FileManager.default.createDirectory(at: fdDir, withIntermediateDirectories: true)
    let statLine = "\(pid) (\(comm)) S 1 \(pid) \(pid) 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 100 1024 16\n"
    try statLine.write(to: pidDir.appending(path: "stat"), atomically: true, encoding: .utf8)
    for (index, inode) in inodes.enumerated() {
      try FileManager.default.createSymbolicLink(
        atPath: fdDir.appending(path: "\(index + 3)").path,
        withDestinationPath: "socket:[\(inode)]"
      )
    }
  }
}
