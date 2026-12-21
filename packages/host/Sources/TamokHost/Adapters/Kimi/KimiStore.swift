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
  /// A session a Kimi process has open, from `sessions/<workspace>/<session id>/presence/<pid>-<uuid>.json`.
  struct Open: Equatable, Sendable {
    let marker: String
    let openedAt: Date

    var directory: String {
      ((marker as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
    }

    var session: String {
      (directory as NSString).lastPathComponent
    }
  }

  struct State: Equatable, Sendable {
    var title: String?
    var cwd: String?
  }

  static let maxMarkerBytes = 4096
  static let maxStateBytes = 1024 * 1024
  /// Workspaces and sessions looked through for one process.
  static let maxEntries = 32768
  /// Kimi writes when its process started, which the kernel also knows.
  static let clockTolerance: TimeInterval = 5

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

  // MARK: Open sessions

  /// Every session one of `processes` (pid and start time) has open. Kimi 2.9 and later keep a marker in a session for
  /// as long as they have it open, also while idle and when it is open read-only (`sessionPresenceService.ts`).
  /// Nil when not all sessions could be looked through.
  func openSessions(of processes: [Int32: Date]) -> [Open]? {
    guard let earliest = processes.values.min() else { return [] }
    let since = earliest.timeIntervalSince1970 - Self.clockTolerance
    var folders: [String] = []
    var left = Self.maxEntries
    let sessions = root + "/sessions"
    guard let workspaces = names(in: sessions, left: &left) else { return nil }
    for workspace in workspaces {
      guard let found = names(in: sessions + "/" + workspace, left: &left, where: { fd, session in
        // Adding a marker touches its folder, so most sessions need no more than this look.
        var info = stat()
        return KimiParsers.isSessionID(session)
          && fstatat(fd, session + "/presence", &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFDIR
          && Double(PlatformStat.modifiedTimestamp(info).seconds) >= since
      }) else { return nil }
      folders += found.map { [sessions, workspace, $0, "presence"].joined(separator: "/") }
    }
    var open: [Open] = []
    for folder in folders {
      guard let markers = names(in: folder, left: &left) else { return nil }
      open += markers.compactMap { marker(folder + "/" + $0, processes: processes) }
    }
    return open
  }

  /// Nil unless the marker is there and names one of `processes`, and not an earlier one with the same pid.
  func marker(_ path: String, processes: [Int32: Date]) -> Open? {
    let name = (path as NSString).lastPathComponent
    guard name.hasSuffix(".json"), let pid = name.split(separator: "-").first.flatMap({ Int32($0) }),
          let started = processes[pid] else { return nil }
    return BoundedFile.open(path, io: KimiFileIO()) { file -> Open? in
      guard let object = file.whole(maxBytes: Self.maxMarkerBytes).flatMap(JSONLines.object),
            (object["version"] as? NSNumber)?.intValue == 1, (object["pid"] as? NSNumber)?.int32Value == pid,
            let startedAt = ISODate.fromMilliseconds(object["startedAt"]),
            abs(startedAt.timeIntervalSince(started)) <= Self.clockTolerance else { return nil }
      return Open(marker: path, openedAt: file.stat.modified)
    }
  }

  /// The names in a folder that pass `include`. Nil when it cannot be read or the budget is spent. A folder that is
  /// gone, or is a file, has none.
  private func names(
    in folder: String, left: inout Int, where include: (Int32, String) -> Bool = { _, _ in true }
  ) -> [String]? {
    let fd = PlatformFile.openNoFollowAny(folder, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return [ENOENT, ENOTDIR, ELOOP].contains(errno) ? [] : nil }
    guard let directory = fdopendir(fd) else {
      close(fd)
      return nil
    }
    defer { closedir(directory) }
    var names: [String] = []
    while let entry = readdir(directory) {
      guard let name = PlatformDirent.name(entry), !name.hasPrefix(".") else { continue }
      left -= 1
      guard left >= 0 else { return nil }
      if include(fd, name) {
        names.append(name)
      }
    }
    return names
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
