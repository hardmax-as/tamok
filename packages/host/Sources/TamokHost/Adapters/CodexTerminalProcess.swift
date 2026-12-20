#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

enum CodexTerminalProcess {
  /// Job control keeps a stopped Codex under the same shell as the next foreground job.
  static func isForeground(_ child: Int32, of shell: Int32) -> Bool? {
    #if os(macOS)
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      guard proc_pidinfo(child, PROC_PIDTBSDINFO, 0, &info, size) == size,
            info.pbi_ppid == UInt32(exactly: shell) else { return nil }
      if info.pbi_status == SSTOP {
        return false
      }
      guard info.e_tdev != UInt32.max, info.e_tpgid > 0 else { return nil }
      return info.pbi_pgid == info.e_tpgid
    #elseif os(Linux)
      guard let info = LinuxProcessTable.readStat(pid: child), info.ppid == shell else { return nil }
      if info.isStopped {
        return false
      }
      guard info.ttyNr > 0, info.tpgid > 0 else { return nil }
      return info.pgrp == info.tpgid
    #else
      _ = (child, shell)
      return nil
    #endif
  }

  /// Only the terminal clients themselves are queried. A shared daemon may write several terminals' threads.
  static func writableRollouts(pids: [Int32], runner: any CommandRunner) async -> [Int32: Set<String>]? {
    let list = pids.map(String.init).joined(separator: ",")
    let request = CommandRequest(
      "/usr/sbin/lsof", ["-nP", "-a", "-p", list, "-d", "0-2147483647", "-F0pftan"],
      timeout: .seconds(2), maxOutputBytes: 1024 * 1024
    )
    guard let result = try? await runner.run(request), !result.truncated, result.status == 0 else { return nil }
    return paths(in: result.stdout)
  }

  /// NUL-delimited names can contain newlines. Pid and fd records start after a record separator.
  static func paths(in output: Data) -> [Int32: Set<String>] {
    var paths: [Int32: Set<String>] = [:]
    var pid: Int32?
    var writable = false
    var regular = false
    for raw in output.split(separator: 0) {
      let field = raw.drop(while: { $0 == 10 })
      guard let tag = field.first, let value = String(bytes: field.dropFirst(), encoding: .utf8) else { continue }
      switch tag {
      case UInt8(ascii: "p"): pid = Int32(value)
      case UInt8(ascii: "f"):
        writable = false
        regular = false
      case UInt8(ascii: "a"): writable = value == "u" || value == "w"
      case UInt8(ascii: "t"): regular = value == "REG"
      case UInt8(ascii: "n"):
        if let pid, writable, regular, value.hasSuffix(".jsonl"),
           (value as NSString).lastPathComponent.hasPrefix("rollout-")
        {
          paths[pid, default: []].insert(value)
        }
      default: break
      }
    }
    return paths
  }
}
