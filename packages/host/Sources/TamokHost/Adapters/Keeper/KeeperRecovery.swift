#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// The keeper holds flock on the pane directory through child exit. Recovery retires only the recorded
/// socket inode and starts the replacement in a newly reserved directory.
struct KeeperRecovery {
  let directory: KeeperDirectory
  let rules: [KeeperResumeRule]
  let audit: AuditLog
  typealias Launch = (KeeperResumeRecord, Bool) throws -> String
  static let stale = WireError(code: .refused, message: "This saved resume is no longer available.")

  func names() -> [String] {
    guard let root = directory.openRoot() else { return [] }
    guard let stream = fdopendir(root) else { close(root); return [] }
    defer { closedir(stream) }
    var names: [String] = []
    for _ in 0 ..< 256 {
      guard let entry = readdir(stream) else { return names.sorted() }
      guard let name = PlatformDirent.name(entry), name.utf8.count <= 48, Self.valid(name) else { continue }
      names.append(name)
    }
    return []
  }

  private static func valid(_ name: String) -> Bool {
    name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_-]{0,47}/) != nil
  }

  private func locked(_ name: String) -> FileHandle? {
    guard Self.valid(name), let fd = KeeperDirectory(path: directory.path + "/" + name).openRoot() else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    return flock(fd, LOCK_EX | LOCK_NB) == 0 ? handle : nil
  }

  private func record(_ pane: Int32) -> KeeperResumeRecord? {
    let fd = openat(pane, "resume.v1", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard geteuid() != 0, fstat(fd, &info) == 0, info.st_mode & (S_IFMT | 0o777) == S_IFREG | 0o600,
          info.st_uid == geteuid(), info.st_size <= 16384,
          let bytes = try? handle.read(upToCount: 16385), let record = KeeperResumeRecord(bytes),
          record.ownerIsGone, KeeperDirectory(path: record.home).isAvailable,
          URL(fileURLWithPath: record.home).deletingLastPathComponent().path == directory.path
    else { return nil }
    return record
  }

  private func absent(_ filename: String, in fd: Int32) -> Bool {
    var info = stat()
    return fstatat(fd, filename, &info, AT_SYMLINK_NOFOLLOW) < 0 && errno == ENOENT
  }

  private func canAutoResume(_ fd: Int32) -> Bool {
    guard absent("resume.failed", in: fd) else { return false }
    if absent("resume.automatic", in: fd) {
      return true
    }
    var info = stat()
    return fstatat(fd, "resume.stable", &info, AT_SYMLINK_NOFOLLOW) == 0
      && info.st_uid == geteuid() && info.st_mode & (S_IFMT | 0o777) == S_IFREG | 0o600
  }

  func offer(_ name: String) -> (row: SessionSummary, automatic: Bool)? {
    guard let lease = locked(name) else { return nil }
    defer { try? lease.close() }
    let fd = lease.fileDescriptor
    guard let record = record(fd) else { return nil }
    let claimed = !absent("resume.claim", in: fd)
    let available = !claimed && record.pathsMatch
    var row = SessionSummary(
      id: name, title: available ? "Resumable conversation" : "Resume needs attention",
      agent: URL(fileURLWithPath: record.executable).lastPathComponent, source: "keeper",
      cwd: record.cwd, state: .idle, statusSource: .stateFile, updatedAt: record.date,
      preview: claimed ? "A resume was attempted. Check the audit log." : nil
    )
    if available {
      row.keeperResume = .init(revision: record.digest, command: record.preview)
    }
    return (row, available && canAutoResume(fd) && rules.contains { $0.allows(record) })
  }

  /// Only the recorded socket can be retired, under the old pane's lifecycle lock.
  private func retireEndpoint(in fd: Int32, record: KeeperResumeRecord) throws {
    var info = stat()
    if fstatat(fd, "keeper.v1", &info, AT_SYMLINK_NOFOLLOW) == 0 {
      guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid(),
            info.st_dev == record.socketDevice, info.st_ino == record.socketInode,
            unlinkat(fd, "keeper.v1", 0) == 0 else { throw Self.stale }
    } else if errno != ENOENT {
      throw Self.stale
    }
  }

  private func claimAndLaunch(
    _ record: KeeperResumeRecord,
    in fd: Int32,
    automatic: Bool,
    launch: Launch
  ) throws -> String {
    let claim = openat(fd, "resume.claim", O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard claim >= 0 else { throw Self.stale }
    defer { close(claim) }
    guard fsync(claim) == 0, fsync(fd) == 0 else { throw Self.stale }
    try retireEndpoint(in: fd, record: record)
    let id: String
    do {
      id = try launch(record, automatic)
    } catch let error as WireError where error == KeeperStart.unavailable || error == KeeperStart.resumeExecFailed {
      // The launcher confirmed that exec never happened. A new tap can retry.
      _ = renameat(fd, "resume.claim", fd, "resume.failed")
      _ = fsync(fd)
      throw error
    }
    unlinkat(fd, "resume.v1", 0)
    return id
  }

  func start(
    name: String,
    revision: String,
    device: String?,
    authorized: () async -> Bool = { true },
    isolation _: isolated (any Actor)? = #isolation,
    launch: Launch
  ) async throws -> String {
    guard let lease = locked(name) else { throw Self.stale }
    defer { try? lease.close() }
    let fd = lease.fileDescriptor
    guard let record = record(fd), record.digest == revision, record.pathsMatch, absent("resume.claim", in: fd)
    else { throw Self.stale }
    if device == nil {
      guard canAutoResume(fd), rules.contains(where: { $0.allows(record) }) else { throw Self.stale }
    }
    var entry = AuditEntry(
      time: Date(),
      deviceId: device ?? "keeper-rule",
      sessionId: "keeper:" + name,
      kind: .resumeSession,
      byteCount: 0,
      result: "ok",
      detail: device == nil ? "rule" : "tap"
    )
    if device == nil {
      try await audit.recordIntent(entry)
    }
    do {
      guard await authorized(), record.pathsMatch else { throw Self.stale }
      let id = try claimAndLaunch(record, in: fd, automatic: device == nil, launch: launch)
      if device == nil {
        await audit.recordOutcome(entry)
      }
      return id
    } catch {
      entry.result = ClientConnection.wireError(error).code.rawValue
      if device == nil {
        await audit.recordOutcome(entry)
      }
      throw error
    }
  }
}
