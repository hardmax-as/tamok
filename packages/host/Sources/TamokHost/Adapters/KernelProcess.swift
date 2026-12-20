#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Process facts any user can read. `proc_pidinfo(PROC_PIDTBSDINFO)` refuses a process owned by another user
/// (EPERM), such as the setuid-root `/usr/bin/login` a terminal app starts inside each zmx session, so terminal
/// identity reads the kernel process table through `sysctl(KERN_PROC_PID)`, as `ps` does.
enum KernelProcess {
  struct Facts: Equatable {
    let parent: pid_t
    let startSeconds: UInt64
    let startMicros: UInt64
  }

  static func facts(_ pid: pid_t) -> Facts? {
    guard pid > 0 else { return nil }
    #if os(macOS)
      var info = kinfo_proc()
      var size = MemoryLayout<kinfo_proc>.stride
      var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
      guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.stride,
            info.kp_proc.p_pid == pid else { return nil }
      let start = info.kp_proc.p_starttime
      guard start.tv_sec > 0, start.tv_usec >= 0 else { return nil }
      return Facts(
        parent: info.kp_eproc.e_ppid, startSeconds: UInt64(start.tv_sec), startMicros: UInt64(start.tv_usec)
      )
    #elseif os(Linux)
      guard let stat = LinuxProcessTable.readStat(pid: pid) else { return nil }
      let ticksPerSecond = UInt64(max(1, sysconf(Int32(_SC_CLK_TCK))))
      let boot = LinuxProcessTable.bootTimeSeconds()
      let sec = boot &+ (stat.startTicks / ticksPerSecond)
      let usec = (stat.startTicks % ticksPerSecond) * 1_000_000 / ticksPerSecond
      return Facts(parent: stat.ppid, startSeconds: sec, startMicros: usec)
    #else
      return nil
    #endif
  }
}
