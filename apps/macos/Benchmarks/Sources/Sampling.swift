import Darwin
import Foundation

/// How a process is counted. Children such as shells and agents are reported apart from the app.
enum Role: String, Codable, CaseIterable {
  case app, helpers, children
}

/// Decides which processes belong to the app under test.
struct ProcessGroups {
  let app: pid_t
  /// Active runs: every process carrying this run's environment tag belongs to the run.
  let tag: String?
  /// Passive sampling: processes whose executable lives in this bundle (such as a zmx daemon
  /// that detached from the app) count as helpers.
  let bundle: String?

  func classify() -> [Role: Set<pid_t>] {
    let pids = Processes.all()
    var roots: Set<pid_t> = [app]
    if let tag {
      let needle = "TB_RUN_ID=" + tag
      roots.formUnion(pids.filter { Processes.environment(of: $0)?.contains(needle) == true })
    }
    if let bundle {
      roots.formUnion(pids.filter { Processes.path(of: $0)?.hasPrefix(bundle + "/") == true })
    }
    var roles: [Role: Set<pid_t>] = [.app: [app], .helpers: [], .children: []]
    for pid in roots.union(Processes.descendants(of: roots, in: pids)) where pid != app {
      roles[isHelper(pid) ? .helpers : .children, default: []].insert(pid)
    }
    return roles
  }

  private func isHelper(_ pid: pid_t) -> Bool {
    guard let path = Processes.path(of: pid) else { return false }
    if path.hasSuffix("/tb-fixture-shell") {
      return false
    }
    if let bundle, path.hasPrefix(bundle + "/") {
      return true
    }
    let name = URL(filePath: path).lastPathComponent
    return tag != nil ? !["zsh", "bash", "sh", "fish"].contains(name) : name == "zmx"
  }
}

/// CPU, wakeups and memory of one role over a measurement window.
struct GroupUsage: Codable {
  var processes = 0
  var cpuPercent = 0.0
  var wakeupsPerSecond = 0.0
  var footprintMiB: Double?
  var footprintMaxMiB: Double?
  var footprintSamples = 0
  var expectedFootprintSamples = 0
  var energyMillijoules = 0.0
  /// CPU of short-lived processes this role started and already reaped, such as `git`.
  var reapedCPUPercent = 0.0
}

struct UsageReport: Codable {
  let seconds: Double
  let roles: [String: GroupUsage]

  var line: String {
    Role.allCases.compactMap { role in
      roles[role.rawValue].map { usage in
        let memory = usage.footprintMiB.map { String(format: "%.1f MiB", $0) }
          ?? "incomplete (\(usage.footprintSamples)/\(usage.expectedFootprintSamples) samples)"
        return String(
          format: "%@ %d: cpu %.2f%% (+%.2f%% reaped) wake %.1f/s mem %@",
          role.rawValue, usage.processes, usage.cpuPercent, usage.reapedCPUPercent, usage.wakeupsPerSecond,
          memory
        )
      }
    }.joined(separator: " | ")
  }
}

/// Cumulative counters at the start of a measurement window.
struct UsageWindow {
  let groups: ProcessGroups
  /// The processes found at the start. Memory samples use these to keep each sample cheap.
  let roles: [Role: Set<pid_t>]
  let start: UInt64
  let first: [pid_t: Usage]
  var memory: [Role: [UInt64]] = [:]
  var samplingAttempts = 0
}

enum Sampler {
  static func begin(_ groups: ProcessGroups) -> UsageWindow {
    let roles = groups.classify()
    var first: [pid_t: Usage] = [:]
    for pid in roles.values.flatMap(\.self) {
      first[pid] = Usage.read(pid)
    }
    return UsageWindow(groups: groups, roles: roles, start: BenchClock.now(), first: first)
  }

  /// Adds one memory sample per role. Call it about once a second during the window.
  static func sampleMemory(_ window: inout UsageWindow, read: (pid_t) -> Usage? = Usage.read) {
    window.samplingAttempts += 1
    for (role, pids) in window.roles {
      let footprints = pids.compactMap { read($0)?.footprint }
      if role == .app, footprints.isEmpty {
        continue
      }
      window.memory[role, default: []].append(footprints.reduce(0, +))
    }
  }

  static func finish(_ window: UsageWindow) -> UsageReport {
    let elapsed = Double(BenchClock.now() - window.start) / 1e9
    var report: [String: GroupUsage] = [:]
    for (role, pids) in window.groups.classify() {
      var total = usage(pids: pids, first: window.first, elapsed: elapsed)
      let samples = window.memory[role] ?? []
      total.footprintSamples = samples.count
      total.expectedFootprintSamples = window.samplingAttempts
      let appPresent = window.first[window.groups.app] != nil && total.processes == 1
      if let maximum = samples.max(), samples.count == window.samplingAttempts, role != .app || appPresent {
        total.footprintMiB = Double(samples.reduce(0, +)) / Double(samples.count) / 1_048_576
        total.footprintMaxMiB = Double(maximum) / 1_048_576
      }
      report[role.rawValue] = total
    }
    return UsageReport(seconds: elapsed, roles: report)
  }

  /// Samples cumulative counters at both ends of the window and memory once a second.
  static func measure(_ groups: ProcessGroups, seconds: Double) async -> UsageReport {
    var window = begin(groups)
    let deadline = window.start + UInt64(seconds * 1e9)
    var now = BenchClock.now()
    while now < deadline {
      await BenchClock.pause(min(1000, Double(deadline - now) / 1e6))
      sampleMemory(&window)
      now = BenchClock.now()
    }
    return finish(window)
  }

  private static func usage(pids: Set<pid_t>, first: [pid_t: Usage], elapsed: Double) -> GroupUsage {
    var total = GroupUsage()
    var cpu: UInt64 = 0, wakeups: UInt64 = 0, energy: UInt64 = 0, reaped: UInt64 = 0
    for pid in pids {
      guard let end = Usage.read(pid) else { continue }
      let begin = first[pid] ?? Usage()
      total.processes += 1
      cpu += end.cpu &- begin.cpu
      wakeups += end.wakeups &- begin.wakeups
      energy += end.energy &- begin.energy
      reaped += end.reapedCPU &- begin.reapedCPU
    }
    total.cpuPercent = Double(cpu) / 1e9 / elapsed * 100
    total.reapedCPUPercent = Double(reaped) / 1e9 / elapsed * 100
    total.wakeupsPerSecond = Double(wakeups) / elapsed
    total.energyMillijoules = Double(energy) / 1e6
    return total
  }
}
