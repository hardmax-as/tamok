import Foundation
#if os(macOS)
  import Darwin

  extension PlatformProcess {
    /// Live vnode path via `proc_pidpath`. Returns `nil` when a long-lived process's original app bundle has been
    /// replaced in-place by an in-app update (such as Sparkle replacing `Tamok Workspace.app`).
    static func procPidPath(pid: pid_t) -> String? {
      guard pid > 0 else { return nil }
      var bytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
      let capacity = UInt32(bytes.count)
      guard proc_pidpath(pid, &bytes, capacity) > 0,
            let path = String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8), path.hasPrefix("/")
      else { return nil }
      return path
    }

    /// Kernel-recorded executable path from `KERN_PROCARGS2`, preserved after an executable file is unlinked during an
    /// in-place bundle upgrade.
    static func procArgsExecutablePath(pid: pid_t) -> String? {
      guard pid > 0 else { return nil }
      var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
      var length = 0
      guard sysctl(&mib, 3, nil, &length, nil, 0) == 0, length > MemoryLayout<Int32>.size else { return nil }
      var buffer = [UInt8](repeating: 0, count: length)
      guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0, length > MemoryLayout<Int32>.size else { return nil }
      let start = MemoryLayout<Int32>.size
      let slice = buffer[start ..< length]
      guard let end = slice.firstIndex(of: 0), end > start,
            let path = String(bytes: slice[start ..< end], encoding: .utf8), path.hasPrefix("/")
      else { return nil }
      return path
    }
  }
#endif
