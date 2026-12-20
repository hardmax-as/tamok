#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// The stamp of one work-tree file for `ChangedFile.version`: lstat's size, modification and status-change times,
/// inode and mode. Writing, replacing, renaming over, chmod-ing or removing the file changes it, and the status-change
/// time cannot be set back. A symbolic link is stamped itself, never its target.
enum FileVersion {
  static let absent = "absent"

  /// Nil for a path that is not safe or cannot be read for another reason than being gone.
  static func stamp(root: String, path: String) -> String? {
    guard ChangesPath.isSafe(path) else { return nil }
    var info = stat()
    guard lstat((root as NSString).appendingPathComponent(path), &info) == 0 else {
      return errno == ENOENT || errno == ENOTDIR ? absent : nil
    }
    let mtime = PlatformStat.modifiedTimestamp(info)
    let ctime = PlatformStat.changedTimestamp(info)
    let modified = "\(mtime.seconds).\(mtime.nanoseconds)"
    let changed = "\(ctime.seconds).\(ctime.nanoseconds)"
    return "\(info.st_size)-\(modified)-\(changed)-\(info.st_ino)-\(info.st_mode)"
  }
}
