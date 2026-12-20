#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Cross-platform C syscall wrappers to disambiguate from Swift methods named `open`/`read`/`write`/`close`/`fstat`.
enum PlatformC {
  typealias Stat = stat

  static var lastErrno: Int32 {
    errno
  }

  static func open(_ path: UnsafePointer<CChar>, _ oflag: Int32) -> Int32 {
    #if canImport(Darwin)
      Darwin.open(path, oflag)
    #elseif canImport(Glibc)
      Glibc.open(path, oflag)
    #else
      Musl.open(path, oflag)
    #endif
  }

  static func open(_ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 {
    #if canImport(Darwin)
      Darwin.open(path, oflag, mode)
    #elseif canImport(Glibc)
      Glibc.open(path, oflag, mode)
    #else
      Musl.open(path, oflag, mode)
    #endif
  }

  @discardableResult
  static func close(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
      Darwin.close(fd)
    #elseif canImport(Glibc)
      Glibc.close(fd)
    #else
      Musl.close(fd)
    #endif
  }

  static func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    #if canImport(Darwin)
      Darwin.read(fd, buf, count)
    #elseif canImport(Glibc)
      Glibc.read(fd, buf, count)
    #else
      Musl.read(fd, buf, count)
    #endif
  }

  static func write(_ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int) -> Int {
    #if canImport(Darwin)
      Darwin.write(fd, buf, count)
    #elseif canImport(Glibc)
      Glibc.write(fd, buf, count)
    #else
      Musl.write(fd, buf, count)
    #endif
  }

  static func pread(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ count: Int, _ offset: off_t) -> Int {
    #if canImport(Darwin)
      Darwin.pread(fd, buf, count, offset)
    #elseif canImport(Glibc)
      Glibc.pread(fd, buf, count, offset)
    #else
      Musl.pread(fd, buf, count, offset)
    #endif
  }

  static func fstat(_ fd: Int32, _ info: UnsafeMutablePointer<stat>) -> Int32 {
    #if canImport(Darwin)
      Darwin.fstat(fd, info)
    #elseif canImport(Glibc)
      Glibc.fstat(fd, info)
    #else
      Musl.fstat(fd, info)
    #endif
  }

  static func realpath(
    _ path: UnsafePointer<CChar>, _ resolved: UnsafeMutablePointer<CChar>?
  ) -> UnsafeMutablePointer<CChar>? {
    #if canImport(Darwin)
      Darwin.realpath(path, resolved)
    #elseif canImport(Glibc)
      Glibc.realpath(path, resolved)
    #else
      Musl.realpath(path, resolved)
    #endif
  }

  static func exit(_ code: Int32) -> Never {
    #if canImport(Darwin)
      Darwin.exit(code)
    #elseif canImport(Glibc)
      Glibc.exit(code)
    #else
      Musl.exit(code)
    #endif
  }

  @discardableResult
  static func kill(_ pid: pid_t, _ sig: Int32) -> Int32 {
    #if canImport(Darwin)
      Darwin.kill(pid, sig)
    #elseif canImport(Glibc)
      Glibc.kill(pid, sig)
    #else
      Musl.kill(pid, sig)
    #endif
  }

  static func socket(_ domain: Int32, _ type: Int32, _ proto: Int32) -> Int32 {
    #if canImport(Darwin)
      Darwin.socket(domain, type, proto)
    #elseif canImport(Glibc)
      Glibc.socket(domain, type, proto)
    #else
      Musl.socket(domain, type, proto)
    #endif
  }
}

/// Cross-platform POSIX socket, stat and process helpers (TAM-253).
enum PlatformSocket {
  struct PeerCredentials: Equatable, Sendable {
    let pid: pid_t
    let uid: uid_t
    let gid: gid_t
  }

  #if os(Linux)
    private struct LinuxUCred {
      var pid: pid_t = 0
      var uid: uid_t = 0
      var gid: gid_t = 0
    }
  #endif

  static var stream: Int32 {
    #if os(Linux)
      Int32(SOCK_STREAM.rawValue)
    #else
      SOCK_STREAM
    #endif
  }

  static var dgram: Int32 {
    #if os(Linux)
      Int32(SOCK_DGRAM.rawValue)
    #else
      SOCK_DGRAM
    #endif
  }

  static func disableSigpipe(_ fd: Int32) -> Bool {
    #if os(macOS)
      var one: Int32 = 1
      return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
    #else
      _ = fd
      return true
    #endif
  }

  static var sendNoSignalFlags: Int32 {
    #if os(Linux)
      Int32(MSG_NOSIGNAL)
    #else
      0
    #endif
  }

  /// Sends bytes on a socket with `MSG_NOSIGNAL` on Linux so a closed peer never kills the process with `SIGPIPE`.
  static func sendNoSignal(_ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int) -> Int {
    #if canImport(Darwin)
      Darwin.send(fd, buf, count, sendNoSignalFlags)
    #elseif canImport(Glibc)
      Glibc.send(fd, buf, count, sendNoSignalFlags)
    #else
      Musl.send(fd, buf, count, sendNoSignalFlags)
    #endif
  }

  /// Kernel-authenticated peer credentials (`LOCAL_PEERPID` + `getpeereid` on macOS, `SO_PEERCRED` on Linux).
  static func peerCredentials(_ fd: Int32) -> PeerCredentials? {
    #if os(macOS)
      var uid: uid_t = 0
      var gid: gid_t = 0
      var pid: pid_t = 0
      var size = socklen_t(MemoryLayout.size(ofValue: pid))
      guard getpeereid(fd, &uid, &gid) == 0,
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0,
            size == MemoryLayout.size(ofValue: pid), pid > 0
      else { return nil }
      return PeerCredentials(pid: pid, uid: uid, gid: gid)
    #elseif os(Linux)
      var cred = LinuxUCred()
      var size = socklen_t(MemoryLayout.size(ofValue: cred))
      guard getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &size) == 0,
            size == MemoryLayout.size(ofValue: cred), cred.pid > 0
      else { return nil }
      return PeerCredentials(pid: cred.pid, uid: cred.uid, gid: cred.gid)
    #else
      return nil
    #endif
  }

  /// Stable peer identity token (`audit_token_t` on macOS; `ucred` + `/proc/<pid>/stat` start time on Linux).
  static func peerToken(_ fd: Int32) -> Data? {
    #if os(macOS)
      var token = audit_token_t()
      var size = socklen_t(MemoryLayout.size(ofValue: token))
      guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
            size == MemoryLayout.size(ofValue: token)
      else { return nil }
      return withUnsafeBytes(of: token) { Data($0) }
    #elseif os(Linux)
      guard let cred = peerCredentials(fd),
            let stat = LinuxProcessTable.readStat(pid: cred.pid)
      else { return nil }
      var data = Data()
      withUnsafeBytes(of: cred.pid.littleEndian) { data.append(contentsOf: $0) }
      withUnsafeBytes(of: cred.uid.littleEndian) { data.append(contentsOf: $0) }
      withUnsafeBytes(of: cred.gid.littleEndian) { data.append(contentsOf: $0) }
      withUnsafeBytes(of: stat.startTicks.littleEndian) { data.append(contentsOf: $0) }
      return data
    #else
      return nil
    #endif
  }

  /// Connects a Unix domain socket to `path` across BSD (`sun_len`) and Linux (`sockaddr_un`).
  static func connectUnix(_ fd: Int32, path: String) -> Int32 {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
    #if os(macOS)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    #endif
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    let length = socklen_t(MemoryLayout<sockaddr_un>.size)
    return withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        #if canImport(Darwin)
          Darwin.connect(fd, $0, length)
        #elseif canImport(Glibc)
          Glibc.connect(fd, $0, length)
        #elseif canImport(Musl)
          Musl.connect(fd, $0, length)
        #endif
      }
    }
  }
}

enum PlatformStat {
  static func modifiedTimestamp(_ info: stat) -> (seconds: Int, nanoseconds: Int) {
    #if os(macOS)
      (Int(info.st_mtimespec.tv_sec), Int(info.st_mtimespec.tv_nsec))
    #else
      (Int(info.st_mtim.tv_sec), Int(info.st_mtim.tv_nsec))
    #endif
  }

  static func changedTimestamp(_ info: stat) -> (seconds: Int, nanoseconds: Int) {
    #if os(macOS)
      (Int(info.st_ctimespec.tv_sec), Int(info.st_ctimespec.tv_nsec))
    #else
      (Int(info.st_ctim.tv_sec), Int(info.st_ctim.tv_nsec))
    #endif
  }

  static func openExclusiveLock(_ path: String) -> Int32 {
    #if canImport(Darwin)
      return open(path, O_RDWR | O_CREAT | O_EXLOCK | O_CLOEXEC, 0o600)
    #else
      let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
      guard fd >= 0 else { return -1 }
      while flock(fd, LOCK_EX) != 0 {
        if errno == EINTR {
          continue
        }
        let saved = errno
        close(fd)
        errno = saved
        return -1
      }
      return fd
    #endif
  }
}

enum PlatformDirent {
  #if canImport(Darwin)
    typealias Directory = UnsafeMutablePointer<DIR>
  #else
    typealias Directory = OpaquePointer
  #endif

  static func name(_ entry: UnsafePointer<dirent>) -> String? {
    #if canImport(Darwin)
      withUnsafeBytes(of: entry.pointee.d_name) {
        String(bytes: $0.prefix(Int(entry.pointee.d_namlen)), encoding: .utf8)
      }
    #else
      withUnsafeBytes(of: entry.pointee.d_name) { raw in
        let length = raw.firstIndex(of: 0) ?? raw.count
        return String(bytes: raw.prefix(length), encoding: .utf8)
      }
    #endif
  }
}

public enum PlatformProcess {
  private static let sigpipeIgnored: Void = {
    _ = signal(SIGPIPE, SIG_IGN)
  }()

  /// Ignores `SIGPIPE` process-wide (idempotent) so writes to closed pipes or sockets return `EPIPE` instead of killing
  /// the process on Linux.
  public static func ignoreSigpipe() {
    _ = sigpipeIgnored
  }

  /// Raises the process soft `RLIMIT_NOFILE` limit when `launchd` starts `tamok-host` with the macOS default (256),
  /// so watching dozens of Rosta keepers alongside NIO event loops and WebSockets never exhausts file descriptors.
  public static func raiseOpenFileLimit(minimum: UInt64 = 4096) {
    var limit = rlimit()
    #if canImport(Glibc)
      let resource = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
    #else
      let resource = RLIMIT_NOFILE
    #endif
    guard getrlimit(resource, &limit) == 0 else { return }
    let ceiling = min(limit.rlim_max, rlim_t(minimum))
    guard limit.rlim_cur < ceiling else { return }
    limit.rlim_cur = ceiling
    _ = setrlimit(resource, &limit)
  }

  static func currentExecutablePath() -> String? {
    #if os(macOS)
      var bytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
      let capacity = UInt32(bytes.count)
      guard proc_pidpath(getpid(), &bytes, capacity) > 0,
            let path = String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8), path.hasPrefix("/")
      else { return nil }
      return path
    #elseif os(Linux)
      guard let path = LinuxProcessTable.readLink("/proc/self/exe"), path.hasPrefix("/") else { return nil }
      return path
    #else
      return nil
    #endif
  }

  static func executablePath(pid: pid_t) -> String? {
    guard pid > 0 else { return nil }
    #if os(macOS)
      return procPidPath(pid: pid) ?? procArgsExecutablePath(pid: pid)
    #elseif os(Linux)
      guard let path = LinuxProcessTable.readExecutable(pid: pid), path.hasPrefix("/") else { return nil }
      return path
    #else
      return nil
    #endif
  }

  static func bootSessionID() -> String? {
    #if os(macOS)
      var bytes = [CChar](repeating: 0, count: 64)
      var count = bytes.count
      guard sysctlbyname("kern.bootsessionuuid", &bytes, &count, nil, 0) == 0,
            count > 1, let text = String(bytes: bytes.prefix(count - 1).map(UInt8.init(bitPattern:)), encoding: .utf8),
            !text.isEmpty
      else { return nil }
      return text
    #elseif os(Linux)
      return LinuxProcessTable.bootID()
    #else
      return nil
    #endif
  }
}
