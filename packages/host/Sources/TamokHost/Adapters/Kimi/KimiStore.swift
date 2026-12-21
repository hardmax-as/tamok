#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Read-only access to Kimi Code's data folder (`~/.kimi-code`, or the host's own `KIMI_CODE_HOME`).
/// Everything in it is untrusted: reads are capped and never follow a symlink below the folder.
struct KimiStore: Sendable {
  /// A session a running Kimi process is writing, from `locks/sessions/<session id>.lock`.
  struct Lock: Equatable, Sendable {
    let session: String
    let pid: Int32
    let hostname: String
    let startedAt: Date
  }

  /// Changes whenever a lock file is added or removed.
  struct Stamp: Equatable, Sendable {
    let inode: ino_t
    let modified: [Int]
  }

  struct Locks: Sendable {
    var held: [Lock] = []
    var stamp: Stamp?
    /// False when a lock could not be read, so a missing one proves nothing.
    var isComplete = true
  }

  struct State: Equatable, Sendable {
    var title: String?
    var cwd: String?
  }

  /// Kimi leaves a lock behind when it is killed, so old ones pile up slowly.
  static let maxLockFiles = 4096
  static let maxLockBytes = 4096
  static let maxStateBytes = 1024 * 1024
  static let maxBuckets = 4096

  let root: String

  init(_ path: String) {
    // Resolve aliases only in the operator-selected root (for example /var on macOS).
    root = FileAccessPolicy.realPath(path) ?? path
  }

  static func configured(
    home: String = NSHomeDirectory(), environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Self? {
    let path = environment["KIMI_CODE_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.kimi-code"
    return path.hasPrefix("/") && !path.utf8.contains(0) ? Self(path) : nil
  }

  static let hostname: String = {
    var name = [CChar](repeating: 0, count: 256)
    guard gethostname(&name, name.count - 1) == 0 else { return "" }
    return String(bytes: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), encoding: .utf8) ?? ""
  }()

  // MARK: Locks

  /// Kimi holds a session's lock while it works in it and for three seconds afterwards (`sessionRunGateService.ts`).
  /// Returns `previous` when no lock was added or removed since it was read.
  func locks(unchangedFrom previous: Locks? = nil) -> Locks {
    var result = Locks()
    let folder = root + "/locks/sessions"
    let fd = PlatformFile.openNoFollowAny(folder, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else {
      result.isComplete = errno == ENOENT
      return result
    }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == geteuid(), let directory = fdopendir(fd) else {
      close(fd)
      result.isComplete = false
      return result
    }
    defer { closedir(directory) }
    let modified = PlatformStat.modifiedTimestamp(info)
    result.stamp = Stamp(inode: info.st_ino, modified: [modified.seconds, modified.nanoseconds])
    if let previous, previous.isComplete, previous.stamp == result.stamp {
      return previous
    }
    read(directory, fd: fd, folder: folder, into: &result)
    return result
  }

  private func read(_ directory: PlatformDirent.Directory, fd: Int32, folder: String, into result: inout Locks) {
    var info = stat()
    var scanned = 0
    while let entry = readdir(directory) {
      guard let name = PlatformDirent.name(entry), name.hasSuffix(".lock") else { continue }
      let session = String(name.dropLast(".lock".count))
      // Kimi writes its locks as the user and small. Anything else is not from one of the user's processes.
      guard KimiParsers.isSessionID(session), fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
            info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_size <= Self.maxLockBytes
      else { continue }
      scanned += 1
      guard scanned <= Self.maxLockFiles else {
        result.isComplete = false
        return
      }
      if let data = read(folder + "/" + name, maxBytes: Self.maxLockBytes) {
        result.held += [Self.lock(data, session: session)].compactMap(\.self)
      } else if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT {
        // Not just released since the folder was listed.
        result.isComplete = false
      }
    }
  }

  /// `SessionLockHolder` in `persistence/interface/sessionLock.ts`, for the terminal client only. A `kimi web`
  /// server holds the locks of browser sessions, which no terminal shows.
  static func lock(_ data: Data, session: String) -> Lock? {
    guard let object = JSONLines.object(data), (object["version"] as? NSNumber)?.intValue == 1,
          let pid = (object["pid"] as? NSNumber)?.int32Value, pid > 0,
          let token = object["token"] as? String, token.hasPrefix("\(pid):"),
          let hostname = object["hostname"] as? String,
          let startedAt = ISODate.fromMilliseconds(object["startedAt"]),
          object["clientIdentity"] as? String == "kimi_code_cli",
          object["clientDisplayName"] as? String != "Kimi Code Web"
    else { return nil }
    return Lock(session: session, pid: pid, hostname: hostname, startedAt: startedAt)
  }

  // MARK: Sessions

  /// `sessions/<workspace>/<session id>`; nil unless exactly one workspace has the session.
  func sessionDirectory(_ session: String) -> String? {
    guard KimiParsers.isSessionID(session) else { return nil }
    let folder = root + "/sessions"
    let fd = PlatformFile.openNoFollowAny(folder, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    guard let directory = fdopendir(fd) else {
      close(fd)
      return nil
    }
    defer { closedir(directory) }
    var matches: [String] = []
    var scanned = 0
    while let entry = readdir(directory) {
      guard let name = PlatformDirent.name(entry), !name.hasPrefix(".") else { continue }
      scanned += 1
      guard scanned <= Self.maxBuckets else { return nil }
      var info = stat()
      guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR,
            fstatat(fd, name + "/" + session, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR
      else { continue }
      matches.append(folder + "/" + name + "/" + session)
    }
    return matches.count == 1 ? matches[0] : nil
  }

  /// `state.json` (`SessionMeta`); nil when it belongs to another session or cannot be read.
  func state(in directory: String) -> State? {
    guard let data = read(directory + "/state.json", maxBytes: Self.maxStateBytes),
          let object = JSONLines.object(data) else { return nil }
    if let id = object["id"] as? String, id != (directory as NSString).lastPathComponent {
      return nil
    }
    func text(_ key: String) -> String? {
      (object[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    return State(title: text("title"), cwd: text("cwd"))
  }

  static func wirePath(in directory: String) -> String {
    directory + "/agents/main/wire.jsonl"
  }

  private func read(_ path: String, maxBytes: Int) -> Data? {
    BoundedFile.open(path, io: KimiFileIO()) { $0.whole(maxBytes: maxBytes) }
  }
}

/// `BoundedFile` reads of the user's own regular files, with no symlink in any path component.
struct KimiFileIO: BoundedFileIO {
  private let system = SystemFileIO()

  func open(_ path: String) -> Int32 {
    PlatformFile.openNoFollowAny(path, flags: O_RDONLY | O_NONBLOCK | O_CLOEXEC)
  }

  func fstat(_ descriptor: Int32) -> PlatformC.Stat? {
    system.fstat(descriptor).flatMap { $0.st_uid == geteuid() ? $0 : nil }
  }

  func pread(_ descriptor: Int32, _ buffer: UnsafeMutableRawBufferPointer, _ offset: off_t) -> Int {
    system.pread(descriptor, buffer, offset)
  }

  func close(_ descriptor: Int32) {
    system.close(descriptor)
  }
}
