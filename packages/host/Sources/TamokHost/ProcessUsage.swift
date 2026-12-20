#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// One process in the kernel's process table.
struct ProcessNode: Equatable, Sendable {
  let pid: pid_t
  let parent: pid_t
  /// Microseconds since 1970. With the pid it tells a reused pid apart.
  let start: UInt64
  /// Exited, but its parent has not reaped it yet. A zombie has no usage of its own left to read.
  let zombie: Bool
}

/// What macOS reports for one process (`proc_pid_rusage`).
enum ProcessReading: Equatable, Sendable {
  /// CPU time in nanoseconds: the process's own, and that of the children it has reaped. Memory is the physical
  /// footprint in bytes, the figure Activity Monitor shows.
  case usage(cpu: UInt64, children: UInt64, memory: UInt64)
  /// Another user's process (EPERM), such as a setuid-root `login`.
  case unreadable
  /// It exited between the table read and this read.
  case gone
}

/// The kernel reads behind `SessionResourceSource` (TAM-137). Every call only reads; nothing is signalled or
/// changed. Measured in docs/versions/2026-12-04-process-usage-reads.md.
enum ProcessUsage {
  /// The whole process table (`sysctl(KERN_PROC_ALL)` on macOS, `/proc` on Linux).
  static func table() -> [pid_t: ProcessNode] {
    #if os(macOS)
      var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
      for _ in 0 ..< 3 {
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        // Room for processes started between the two calls.
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 64)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else {
          if errno == ENOMEM {
            continue
          }
          return [:]
        }
        var nodes: [pid_t: ProcessNode] = [:]
        nodes.reserveCapacity(size / MemoryLayout<kinfo_proc>.stride)
        for info in procs.prefix(size / MemoryLayout<kinfo_proc>.stride) {
          let start = info.kp_proc.p_starttime
          nodes[info.kp_proc.p_pid] = ProcessNode(
            pid: info.kp_proc.p_pid, parent: info.kp_eproc.e_ppid,
            start: UInt64(max(0, start.tv_sec)) * 1_000_000 + UInt64(max(0, start.tv_usec)),
            zombie: info.kp_proc.p_stat == SZOMB
          )
        }
        return nodes
      }
      return [:]
    #elseif os(Linux)
      let ticksPerSecond = UInt64(max(1, sysconf(Int32(_SC_CLK_TCK))))
      let boot = LinuxProcessTable.bootTimeSeconds()
      let stats = LinuxProcessTable.scanStats()
      var nodes: [pid_t: ProcessNode] = [:]
      nodes.reserveCapacity(stats.count)
      for (pid, stat) in stats {
        let sec = boot &+ (stat.startTicks / ticksPerSecond)
        let usec = (stat.startTicks % ticksPerSecond) * 1_000_000 / ticksPerSecond
        nodes[pid] = ProcessNode(
          pid: pid, parent: stat.ppid, start: sec &* 1_000_000 &+ usec, zombie: stat.isZombie
        )
      }
      return nodes
    #else
      return [:]
    #endif
  }

  static func read(_ pid: pid_t) -> ProcessReading {
    #if os(macOS)
      var info = rusage_info_v4()
      let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
      }
      guard result == 0 else { return errno == EPERM ? .unreadable : .gone }
      return .usage(
        cpu: nanoseconds(info.ri_user_time &+ info.ri_system_time),
        children: nanoseconds(info.ri_child_user_time &+ info.ri_child_system_time),
        memory: info.ri_phys_footprint
      )
    #elseif os(Linux)
      guard let stat = LinuxProcessTable.readStat(pid: pid) else { return .gone }
      guard LinuxProcessTable.readUID(pid: pid) == geteuid() else { return .unreadable }
      let ticksPerSecond = UInt64(max(1, sysconf(Int32(_SC_CLK_TCK))))
      let pageSize = UInt64(max(1, sysconf(Int32(_SC_PAGESIZE))))
      let cpu = (stat.utimeTicks &+ stat.stimeTicks) &* (1_000_000_000 / ticksPerSecond)
      let children = (stat.cutimeTicks &+ stat.cstimeTicks) &* (1_000_000_000 / ticksPerSecond)
      return .usage(cpu: cpu, children: children, memory: stat.rssPages &* pageSize)
    #else
      return .unreadable
    #endif
  }

  #if os(macOS)
    /// `proc_pid_rusage` reports CPU time in Mach ticks, not nanoseconds: 125/3 ns per tick on Apple silicon.
    private static let timebase: (numer: UInt64, denom: UInt64) = {
      var info = mach_timebase_info()
      guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 else { return (1, 1) }
      return (UInt64(info.numer), UInt64(info.denom))
    }()

    static func nanoseconds(_ ticks: UInt64) -> UInt64 {
      let (numer, denom) = timebase
      return ticks / denom * numer + ticks % denom * numer / denom
    }
  #endif
}
