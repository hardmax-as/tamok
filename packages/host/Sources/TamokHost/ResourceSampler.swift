#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Sums each session's process tree from one kernel snapshot to the next (TAM-137) and collects TCP `LISTEN`
/// loopback/wildcard ports owned by those processes (`TAM-245`). Pure: the table and readings come from the caller,
/// so tests drive it with made-up processes.
///
/// CPU counts a process's own time since the previous sample, plus time its reaped children used. That second part
/// keeps a build's short compiler processes, which start and exit between two samples, in the figure. A child that
/// an earlier sample already counted is subtracted again when its parent reaps it, so its time counts only once.
struct ResourceSampler {
  /// At most this many processes per session tree, so one runaway tree cannot make a sample slow.
  static let maxProcesses = 4096

  struct Key: Hashable {
    let pid: pid_t
    let start: UInt64
  }

  private struct Seen {
    let parent: Key?
    let cpu: UInt64
    let children: UInt64
  }

  private var seen: [Key: Seen] = [:]
  private var sessions: Set<String> = []
  private var last: (wall: UInt64, instant: ContinuousClock.Instant)?

  /// `roots` lists, per session, the processes whose whole subtrees count. `wall` is microseconds since 1970, as
  /// process start times are.
  mutating func sample(
    table: [pid_t: ProcessNode],
    roots: [String: [pid_t]],
    wall: UInt64,
    instant: ContinuousClock.Instant,
    read: (pid_t) -> ProcessReading,
    ports: (pid_t) -> [ListeningPort] = { _ in [] },
    portScanBudget: Duration = .milliseconds(150)
  ) -> [String: SessionResourceUsage] {
    let children = Dictionary(grouping: table.values, by: \.parent).mapValues { $0.map(\.pid) }
    let elapsed = last.map { Double(($0.instant.duration(to: instant)).nanoseconds) } ?? 0
    var readings: [pid_t: ProcessReading] = [:]
    var discoveredPorts: [pid_t: [ListeningPort]] = [:]
    var (next, reaped) = carryZombiesAndReaped(table: table)
    let portDeadline = ContinuousClock.now + portScanBudget
    var result: [String: SessionResourceUsage] = [:]
    for (session, sessionRoots) in roots {
      var usage = SessionResourceUsage(cpuPercent: nil, memoryBytes: 0, processes: 0, unreadable: 0)
      var cpu: UInt64 = 0
      var sessionPorts: [ListeningPort] = []
      for node in members(of: sessionRoots, table: table, children: children) where !node.zombie {
        let reading = readings[node.pid] ?? read(node.pid)
        readings[node.pid] = reading
        guard case let .usage(own, reapedChildren, memory) = reading else {
          if reading == .unreadable {
            usage.processes += 1
            usage.unreadable += 1
          }
          continue
        }
        usage.processes += 1
        usage.memoryBytes &+= memory
        let key = Key(pid: node.pid, start: node.start)
        cpu &+= spent(key: key, own: own, children: reapedChildren, reaped: reaped[key] ?? 0)
        next[key] = Seen(
          parent: table[node.parent].map { Key(pid: $0.pid, start: $0.start) },
          cpu: own,
          children: reapedChildren
        )
        if ContinuousClock.now < portDeadline {
          let pidPorts = discoveredPorts[node.pid] ?? ports(node.pid)
          discoveredPorts[node.pid] = pidPorts
          sessionPorts.append(contentsOf: pidPorts)
        }
      }
      if sessions.contains(session), elapsed > 0 {
        usage.cpuPercent = (Double(cpu) / elapsed * 1000).rounded() / 10
      }
      let cleanPorts = ListeningPort.sanitizedList(sessionPorts)
      usage.listeningPorts = cleanPorts.isEmpty ? nil : cleanPorts
      result[session] = usage
    }
    seen = next
    sessions = Set(result.keys)
    last = (wall, instant)
    return result
  }

  private func carryZombiesAndReaped(table: [pid_t: ProcessNode]) -> (next: [Key: Seen], reaped: [Key: UInt64]) {
    var next: [Key: Seen] = [:]
    var reaped: [Key: UInt64] = [:]
    for (key, record) in seen {
      if let node = table[key.pid], node.start == key.start {
        if node.zombie {
          next[key] = record
        }
      } else if let parent = record.parent {
        reaped[parent, default: 0] &+= record.cpu &+ record.children
      }
    }
    return (next, reaped)
  }

  /// CPU nanoseconds `key` used since the previous sample.
  private func spent(key: Key, own: UInt64, children: UInt64, reaped: UInt64) -> UInt64 {
    if let before = seen[key] {
      let ownDelta = own >= before.cpu ? own - before.cpu : 0
      let childDelta = children >= before.children ? children - before.children : 0
      return ownDelta &+ (childDelta >= reaped ? childDelta - reaped : 0)
    }
    // Started since the previous sample, so all its time falls in this interval. An older process seen for the first
    // time, as in a session's first sample, adds nothing.
    guard let last, key.start >= last.wall else { return 0 }
    return own &+ children
  }

  /// The roots and all their descendants, each once. A root at pid 1 or below would take in the whole machine.
  private func members(
    of roots: [pid_t], table: [pid_t: ProcessNode], children: [pid_t: [pid_t]]
  ) -> [ProcessNode] {
    var queue = roots.filter { $0 > 1 }
    var visited: Set<pid_t> = []
    var found: [ProcessNode] = []
    while let pid = queue.popLast(), found.count < Self.maxProcesses {
      guard visited.insert(pid).inserted, let node = table[pid] else { continue }
      found.append(node)
      queue.append(contentsOf: children[pid] ?? [])
    }
    return found
  }
}

/// Read-only in-process `libproc` inspection of TCP `LISTEN` loopback/wildcard sockets owned by one PID (`TAM-245`).
/// Never forks a child process, never touches DNS, and caps inspected file descriptors to stay fast and safe.
enum ListeningPortScanner {
  /// Upper bound on file descriptors inspected per process so huge ulimits never stall sampling.
  static let maxFDsPerProcess = 2048

  /// Start of the IANA dynamic/private ephemeral port range (`49152...65535`). OS-assigned loopback IPC/RPC ports
  /// (such as coding agents' internal servers) land here; user-facing dev servers listen below `49152`.
  static let ephemeralPortStart = 49152

  /// Lowercased basenames of internal coding agents, Tamok binaries, terminal multiplexers, and language servers
  /// whose loopback listeners are internal IPC rather than user-facing dev servers.
  static let ignoredProcessNames: Set<String> = [
    "agy",
    "claude",
    "claude-code",
    "codex",
    "gemini",
    "kimi",
    "kimi-code",
    "opencode",
    "tamok-host",
    "rosta",
    "zmx",
    "tmux",
    "herdr",
    "zellij",
    "rex",
    "rex-server",
    "language_server",
  ]

  /// Lowercased filename prefixes of platform-suffixed helper binaries (e.g. `language_server_macos_arm`).
  static let ignoredProcessPrefixes: [String] = [
    "language_server_",
  ]

  /// Returns `true` when `port` and `processName` represent a user-facing dev server rather than an OS ephemeral
  /// port (`>= 49152`) or an internal coding-agent / Tamok / multiplexer / language-server binary.
  static func isDevServerPort(port: Int, processName: String?) -> Bool {
    guard ListeningPort.validPortRange.contains(port), port < ephemeralPortStart else { return false }
    return !isIgnoredProcess(processName)
  }

  static func isIgnoredProcess(_ processName: String?) -> Bool {
    guard let raw = processName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return false
    }
    let base = (raw as NSString).lastPathComponent.lowercased()
    if ignoredProcessNames.contains(base) {
      return true
    }
    return ignoredProcessPrefixes.contains { base.hasPrefix($0) }
  }

  static func listeningPorts(for pid: pid_t, filterDevServers: Bool = true) -> [ListeningPort] {
    #if canImport(Darwin)
      guard pid > 1 else { return [] }
      let byteCount = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
      guard byteCount > 0 else { return [] }
      let stride = MemoryLayout<proc_fdinfo>.stride
      let capacity = min(Int(byteCount) / stride + 16, maxFDsPerProcess)
      var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
      let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(capacity * stride))
      guard filled > 0 else { return [] }
      let count = min(Int(filled) / stride, capacity)

      var nameCache: String?
      var resolvedName = false
      var found: [ListeningPort] = []
      for index in 0 ..< count {
        let entry = fds[index]
        guard entry.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET), let endpoint = tcpListenEndpoint(
          pid: pid,
          fd: entry.proc_fd
        ) else { continue }
        if filterDevServers, endpoint.port >= ephemeralPortStart {
          continue
        }
        if !resolvedName {
          nameCache = processName(for: pid)
          resolvedName = true
          if filterDevServers, isIgnoredProcess(nameCache) {
            return []
          }
        }
        if let clean = ListeningPort(
          port: endpoint.port, host: endpoint.host, processName: nameCache, pid: pid
        ).sanitized {
          found.append(clean)
          if found.count >= ListeningPort.maxPortsPerSession {
            break
          }
        }
      }
      return found
    #else
      return LinuxProcessTable.listeningPorts(
        pid: pid,
        maxFDs: maxFDsPerProcess,
        maxPorts: ListeningPort.maxPortsPerSession,
        filterDevServers: filterDevServers
      )
    #endif
  }

  #if canImport(Darwin)
    private static func tcpListenEndpoint(pid: pid_t, fd: Int32) -> (host: String, port: Int)? {
      var info = socket_fdinfo()
      let size = Int32(MemoryLayout<socket_fdinfo>.stride)
      let read = proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &info, size)
      guard read == size else { return nil }
      let socket = info.psi
      guard socket.soi_kind == SOCKINFO_TCP, socket.soi_type == SOCK_STREAM else { return nil }
      let tcp = socket.soi_proto.pri_tcp
      guard tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
      let ini = tcp.tcpsi_ini
      let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)))
      guard ListeningPort.validPortRange.contains(port),
            let host = loopbackOrWildcardHost(from: ini) else { return nil }
      return (host, port)
    }

    private static func loopbackOrWildcardHost(from ini: in_sockinfo) -> String? {
      if (ini.insi_vflag & UInt8(INI_IPV4)) != 0 {
        let raw = ini.insi_laddr.ina_46.i46a_addr4.s_addr
        if raw == 0 {
          return "0.0.0.0"
        }
        if UInt32(bigEndian: raw) == INADDR_LOOPBACK {
          return "127.0.0.1"
        }
        return nil
      }
      if (ini.insi_vflag & UInt8(INI_IPV6)) != 0 {
        var addr = ini.insi_laddr.ina_6
        let bytes = withUnsafeBytes(of: &addr) { Array($0) }
        guard bytes.count == 16 else { return nil }
        if bytes.allSatisfy({ $0 == 0 }) {
          return "*"
        }
        if bytes[0 ..< 15].allSatisfy({ $0 == 0 }), bytes[15] == 1 {
          return "::1"
        }
        // IPv4-mapped IPv6 loopback (::ffff:127.0.0.1)
        if bytes[0 ..< 10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF,
           bytes[12] == 127, bytes[13] == 0, bytes[14] == 0, bytes[15] == 1
        {
          return "127.0.0.1"
        }
        return nil
      }
      return nil
    }

    private static func processName(for pid: pid_t) -> String? {
      var buffer = [CChar](repeating: 0, count: 256)
      let length = proc_name(pid, &buffer, UInt32(buffer.count))
      guard length > 0 else { return nil }
      let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
      return String(bytes: bytes, encoding: .utf8)
    }
  #endif
}

private extension Duration {
  var nanoseconds: Int64 {
    let (seconds, attoseconds) = components
    return seconds * 1_000_000_000 + attoseconds / 1_000_000_000
  }
}
