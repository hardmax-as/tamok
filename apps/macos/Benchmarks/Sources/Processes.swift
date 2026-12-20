import Darwin
import Foundation

/// Read-only process inspection for the current user's processes. Nothing here signals a process.
enum Processes {
  static func all() -> [pid_t] {
    let estimate = proc_listallpids(nil, 0)
    guard estimate > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(estimate) + 256)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return pids.prefix(Int(max(0, count))).filter { $0 > 0 }
  }

  static func parent(of pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return pid_t(info.pbi_ppid)
  }

  static func path(of pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return String(cString: buffer)
  }

  static func alive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
  }

  /// The environment block from KERN_PROCARGS2. Only available for processes of the same user.
  static func environment(of pid: pid_t) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
    let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
    var strings = buffer[4 ..< size].split(separator: 0, omittingEmptySubsequences: true)
      .compactMap { String(bytes: $0, encoding: .utf8) }
    // The first string is the executable path, followed by argc arguments, then the environment.
    guard strings.count > Int(argc) else { return [] }
    strings.removeFirst(Int(argc) + 1)
    return strings
  }

  static func descendants(of roots: Set<pid_t>, in pids: [pid_t]) -> Set<pid_t> {
    let parents = Dictionary(uniqueKeysWithValues: pids.compactMap { pid in parent(of: pid).map { (pid, $0) } })
    var found = roots
    var changed = true
    while changed {
      changed = false
      for (pid, parent) in parents where !found.contains(pid) && found.contains(parent) {
        found.insert(pid)
        changed = true
      }
    }
    return found.subtracting(roots)
  }

  /// Every process whose environment carries this run's tag, as inherited from the launched app.
  static func tagged(_ tag: String) -> [pid_t] {
    let needle = "TB_RUN_ID=" + tag
    return all().filter { environment(of: $0)?.contains(needle) == true }
  }
}

/// One `proc_pid_rusage` reading. CPU and energy counters are cumulative.
struct Usage {
  var cpu: UInt64 = 0
  var wakeups: UInt64 = 0
  var footprint: UInt64 = 0
  var energy: UInt64 = 0
  /// Work done by children this process has already reaped, such as short-lived `git` runs.
  var reapedCPU: UInt64 = 0
  var reapedWakeups: UInt64 = 0

  static func read(_ pid: pid_t) -> Usage? {
    var info = rusage_info_v6()
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
    }
    guard result == 0 else { return nil }
    return Usage(
      cpu: BenchClock.nanoseconds(ticks: info.ri_user_time + info.ri_system_time),
      wakeups: info.ri_pkg_idle_wkups + info.ri_interrupt_wkups,
      footprint: info.ri_phys_footprint,
      energy: info.ri_billed_energy,
      reapedCPU: BenchClock.nanoseconds(ticks: info.ri_child_user_time + info.ri_child_system_time),
      reapedWakeups: info.ri_child_pkg_idle_wkups + info.ri_child_interrupt_wkups
    )
  }
}
