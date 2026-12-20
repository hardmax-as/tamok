#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

struct ZmxScreenSize: Equatable, Sendable {
  let columns: Int
  let rows: Int
}

struct ZmxScreenSizeReader {
  private var paths: [dev_t: String] = [:]
  private var expires: ContinuousClock.Instant = .now

  /// Use the shell PID found at discovery. KERN_PROC_PID supplies the controlling device, even
  /// when stdin was redirected. Check it anew so a PID or terminal change can't leave a cached size.
  static func device(shellPID: pid_t) -> dev_t? {
    guard shellPID > 0 else { return nil }
    #if os(macOS)
      var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, shellPID]
      var info = kinfo_proc()
      var length = MemoryLayout.size(ofValue: info)
      guard sysctl(&query, 4, &info, &length, nil, 0) == 0, length == MemoryLayout.size(ofValue: info),
            info.kp_proc.p_flag & P_CONTROLT != 0
      else { return nil }
      return info.kp_eproc.e_tdev
    #elseif os(Linux)
      guard let info = LinuxProcessTable.readStat(pid: shellPID), info.ttyNr > 0 else { return nil }
      return dev_t(info.ttyNr)
    #else
      return nil
    #endif
  }

  mutating func read(device: dev_t?) -> ZmxScreenSize? {
    guard let device else { return nil }
    let now = ContinuousClock.now
    if now >= expires {
      paths.removeAll(keepingCapacity: true)
      expires = now + .seconds(30)
    }
    guard let path = paths[device] ?? Self.path(for: device) else { return nil }
    guard let size = Self.measure(path: path, device: device) else {
      paths.removeValue(forKey: device)
      return nil
    }
    if paths.count < 64 {
      paths[device] = path
    }
    return size
  }

  static func path(for device: dev_t) -> String? {
    #if os(macOS)
      var name = [CChar](repeating: 0, count: 64)
      let tty = name.withUnsafeMutableBufferPointer { buffer in
        devname_r(device, S_IFCHR, buffer.baseAddress, Int32(buffer.count)).map { String(cString: $0) }
      }
      guard let tty, tty.wholeMatch(of: /ttys[0-9]{3,10}/) != nil else { return nil }
      return "/dev/\(tty)"
    #elseif os(Linux)
      // Linux Unix98 PTYs use major 136..143 with minor encoded in bits 0..7 and 20..31.
      let major = (UInt64(device) >> 8) & 0xFFF
      guard (136 ... 143).contains(major) else { return nil }
      let minor = (UInt64(device) & 0xFF) | ((UInt64(device) >> 12) & 0xFFF00)
      return "/dev/pts/\(minor)"
    #else
      return nil
    #endif
  }

  private static func measure(path: String, device: dev_t) -> ZmxScreenSize? {
    let fd = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var status = stat()
    var size = winsize()
    guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFCHR, status.st_rdev == device,
          ioctl(fd, UInt(TIOCGWINSZ), &size) == 0, size.ws_row > 0, size.ws_col > 0
    else { return nil }
    return ZmxScreenSize(columns: Int(size.ws_col), rows: Int(size.ws_row))
  }
}
