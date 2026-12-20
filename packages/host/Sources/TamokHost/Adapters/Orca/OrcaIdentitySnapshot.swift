#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// SQLite may create shared-memory files even on a read-only connection. Give it a private
/// checkpoint + WAL pair. Reject a moving snapshot or a database undergoing rollback recovery.
enum OrcaIdentitySnapshot {
  private struct Stamp: Equatable {
    let inode: ino_t
    let device: dev_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init(_ info: stat) {
      inode = info.st_ino
      device = info.st_dev
      size = info.st_size
      let ctime = PlatformStat.changedTimestamp(info)
      seconds = ctime.seconds
      nanoseconds = ctime.nanoseconds
    }
  }

  private struct Input {
    let file: FileHandle
    let stamp: Stamp

    static func open(_ path: String) throws -> Self? {
      let fd = PlatformFile.openNoFollowAny(path, flags: O_RDONLY | O_NONBLOCK | O_CLOEXEC)
      if fd < 0, errno == ENOENT {
        return nil
      }
      guard fd >= 0 else { throw SourceError.notSupported }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            (0 ... 16 * 1024 * 1024).contains(info.st_size) else { throw SourceError.notSupported }
      return Self(file: file, stamp: Stamp(info))
    }

    func copy(to url: URL) throws {
      let bytes = try file.read(upToCount: Int(stamp.size) + 1) ?? Data()
      guard bytes.count == stamp.size else { throw SourceError.stalePrompt }
      try bytes.write(to: url)
    }
  }

  private static func rollbackJournalIsInactive(_ path: String) throws -> Bool {
    guard let journal = try Input.open(path + "-journal"), journal.stamp.size > 0 else { return true }
    let header = try journal.file.read(upToCount: 8)
    return header?.count == 8 && header?.allSatisfy { $0 == 0 } == true
  }

  static func read<T>(_ url: URL, using query: (URL) -> T) throws -> T {
    let path = url.path
    guard let database = try Input.open(path), try rollbackJournalIsInactive(path) else {
      throw SourceError.notSupported
    }
    let wal = try Input.open(path + "-wal")
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(path: "tamok-orca-" + UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: folder) }
    guard let canonical = FileAccessPolicy.realPath(folder.path) else { throw SourceError.notSupported }
    let copy = URL(fileURLWithPath: canonical + "/identity.db")
    try database.copy(to: copy)
    try wal?.copy(to: folder.appending(path: "identity.db-wal"))
    guard try Input.open(path)?.stamp == database.stamp, try Input.open(path + "-wal")?.stamp == wal?.stamp,
          try rollbackJournalIsInactive(path) else { throw SourceError.stalePrompt }
    return query(copy)
  }
}
