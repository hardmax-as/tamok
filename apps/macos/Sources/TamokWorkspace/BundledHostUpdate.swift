import Darwin
import Foundation

/// After an in-app update (TAM-153) the host job still runs the helper of the replaced app until something restarts
/// it. The new Workspace does that once at launch, for its own job only. The host keeps its pairings in Application
/// Support, outside the app, so a restart keeps them.
nonisolated extension BundledHostInstallation {
  /// This app's installation, also in a disposable launch: the job label comes from this bundle's identifier, so a
  /// restart can only ever reach this app's own host.
  static let running: Self? = {
    guard !CommandLine.arguments.contains("--fixtures"), let identifier = Bundle.main.bundleIdentifier else {
      return nil
    }
    let installation = Self(
      app: Bundle.main.bundleURL, home: FileManager.default.homeDirectoryForCurrentUser, identifier: identifier
    )
    let manifest = installation.app.appending(path: "Contents/Library/LaunchAgents/\(installation.label).plist")
    return FileManager.default.fileExists(atPath: manifest.path) ? installation : nil
  }()

  /// True when the job's process started before this app's helper was put in place, so it runs an older helper.
  /// The helper's status-change time (`st_ctime`) marks that moment: the system sets it when the file is unpacked,
  /// moved or has its attributes changed. Creation and modification dates travel inside the update archive and
  /// date from the build.
  func runsOlderHelper(jobInfo: Data?, processStart: (pid_t) -> Date? = Self.processStart) -> Bool {
    guard let jobInfo, let pid = Self.jobPID(jobInfo), let started = processStart(pid),
          let placed = try? helper.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate
    else { return false }
    return started < placed
  }

  /// Restarts the job when it runs an older helper. Returns whether it restarted.
  /// Only acts from an installed copy in `/Applications` or `~/Applications` so previewing a mounted DMG
  /// never restarts the live host daemon.
  @concurrent func restartIfOutdated() async -> Bool {
    guard installedInApplications else { return false }
    let job = "gui/\(getuid())/\(label)"
    guard runsOlderHelper(jobInfo: LocalCommand.read("/bin/launchctl", ["print", job])) else { return false }
    return LocalCommand.read("/bin/launchctl", ["kickstart", "-k", job]) != nil
  }

  static func processStart(_ pid: pid_t) -> Date? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.stride,
          info.kp_proc.p_pid == pid else { return nil }
    let start = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
  }
}
