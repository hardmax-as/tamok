#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// The hook can have pipes for all three standard streams and no controlling terminal of its own.
struct HookProgramTerminal {
  struct ForegroundInfo: Equatable, Sendable {
    let processGroup: pid_t
    let ttyDevice: dev_t
    let startSeconds: UInt64
    let startMicros: UInt64
  }

  private let owner: pid_t
  private let info: ForegroundInfo
  let persistent: Bool

  init?(owner: pid_t, agent: StartAgent) {
    guard let info = Self.foreground(owner), let args = Self.arguments(owner),
          Self.interactive(args, agent: agent) else { return nil }
    self.owner = owner
    self.info = info
    persistent = !args.contains("--ephemeral") && !args.contains("--no-session-persistence")
  }

  static func interactive(_ args: [String], agent: StartAgent) -> Bool {
    !(agent == .codex && !Set(args).isDisjoint(with: ["app-server", "exec", "e", "mcp-server", "daemon"])) &&
      !(agent == .claude && (args.contains("-p") || args.contains("--print")))
  }

  /// Limit the read to this known ancestor. The kernel returns argc, the image path, padding,
  /// then argv and environment. Inspect only argv, preserving argument boundaries.
  static func arguments(_ pid: pid_t) -> [String]? {
    #if os(macOS)
      var query = [CTL_KERN, KERN_PROCARGS2, pid]
      var bytes = [UInt8](repeating: 0, count: 64 * 1024)
      var length = bytes.count
      guard sysctl(&query, 3, &bytes, &length, nil, 0) == 0, length > MemoryLayout<Int32>.size else { return nil }
      let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
      var tail = bytes[MemoryLayout<Int32>.size ..< length]
      guard argc > 0, argc <= 1024, let end = tail.firstIndex(of: 0) else { return nil }
      tail = tail[end...].drop(while: { $0 == 0 })
      var args: [String] = []
      for _ in 0 ..< argc {
        guard let end = tail.firstIndex(of: 0), let arg = String(bytes: tail[..<end], encoding: .utf8) else {
          return nil
        }
        args.append(arg)
        tail = tail[(end + 1)...]
      }
      return args
    #elseif os(Linux)
      let args = LinuxProcessTable.readCmdline(pid: pid)
      return args.isEmpty ? nil : args
    #else
      _ = pid
      return nil
    #endif
  }

  static func foreground(_ owner: pid_t) -> ForegroundInfo? {
    #if os(macOS)
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      guard proc_pidinfo(owner, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == geteuid(),
            info.pbi_flags & UInt32(PROC_FLAG_CONTROLT) != 0, info.e_tpgid > 0,
            info.e_tpgid == info.pbi_pgid, info.pbi_status != SSTOP else { return nil }
      return ForegroundInfo(
        processGroup: pid_t(bitPattern: info.pbi_pgid),
        ttyDevice: dev_t(bitPattern: info.e_tdev),
        startSeconds: info.pbi_start_tvsec,
        startMicros: info.pbi_start_tvusec
      )
    #elseif os(Linux)
      guard let stat = LinuxProcessTable.readStat(pid: owner),
            LinuxProcessTable.readUID(pid: owner) == geteuid(),
            !stat.isStopped, stat.ttyNr > 0, stat.tpgid > 0, stat.tpgid == stat.pgrp,
            let facts = KernelProcess.facts(owner)
      else { return nil }
      return ForegroundInfo(
        processGroup: stat.pgrp,
        ttyDevice: dev_t(stat.ttyNr),
        startSeconds: facts.startSeconds,
        startMicros: facts.startMicros
      )
    #else
      _ = owner
      return nil
    #endif
  }

  func write(_ bytes: Data) {
    let device = info.ttyDevice
    guard !bytes.isEmpty, bytes.count <= 4096, let path = ZmxScreenSizeReader.path(for: device) else { return }
    let fd = open(path, O_WRONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { return }
    defer { close(fd) }
    var file = stat()
    guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFCHR, file.st_rdev == device,
          let now = Self.foreground(owner), now == info else { return }
    // TOSTOP must not suspend a hook which the agent started in a background process group.
    var mask = sigset_t()
    var previous = sigset_t()
    sigemptyset(&mask)
    sigaddset(&mask, SIGTTOU)
    guard pthread_sigmask(SIG_BLOCK, &mask, &previous) == 0 else { return }
    defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
    _ = bytes.withUnsafeBytes { PlatformC.write(fd, $0.baseAddress, $0.count) }
  }
}
