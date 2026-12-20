#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

struct PiSessionDirectory: Sendable {
  let path: String
  static let maxFileBytes = 8 * 1024 * 1024
  private static let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC

  init(_ path: String) {
    // Resolve aliases only in the operator-selected root (e.g. /var on macOS).
    self.path = FileAccessPolicy.realPath(path) ?? path
  }

  static func configured(home: String = NSHomeDirectory(), env: [String: String] = ProcessInfo.processInfo.environment)
    -> Self?
  {
    func absolute(_ value: String) -> String? {
      let expanded = value.hasPrefix("~/") ? home + value.dropFirst() : value
      return expanded.hasPrefix("/") && !expanded.utf8.contains(0) ? expanded : nil
    }
    if let value = env["PI_CODING_AGENT_SESSION_DIR"] {
      return absolute(value).map(Self.init)
    }
    guard let agent = absolute(env["PI_CODING_AGENT_DIR"] ?? home + "/.pi/agent") else { return nil }
    let agentRoot = Self(agent).path
    if let data = PiSessionFile(agentRoot + "/settings.json", cap: 128 * 1024)?.read(),
       let configured = JSONLines.object(data)?["sessionDir"] as? String
    {
      return absolute(configured).map(Self.init)
    }
    return Self(agentRoot + "/sessions")
  }

  var exists: Bool {
    let fd = PlatformFile.openNoFollowAny(path, flags: Self.flags | O_DIRECTORY)
    guard fd >= 0 else { return false }
    close(fd)
    return true
  }

  /// Enumerate just the flat store and the default per-cwd buckets. The budget includes rejected names.
  func files(until deadline: ContinuousClock.Instant) -> [String] {
    var remaining = 4096
    var files: [(path: String, modified: Int)] = []
    func visit(_ folder: String, buckets: Bool) {
      let fd = PlatformFile.openNoFollowAny(folder, flags: Self.flags | O_DIRECTORY)
      guard fd >= 0 else {
        if errno != ENOENT {
          DiscoveryCoverage.incomplete()
        }; return
      }
      guard let dir = fdopendir(fd) else { DiscoveryCoverage.incomplete(); close(fd); return }
      defer { closedir(dir) }
      while remaining > 0, ContinuousClock.now < deadline, let ent = readdir(dir) {
        remaining -= 1
        let name = PlatformDirent.name(ent)
        guard let name else { continue }
        let file = folder + "/" + name
        if name.hasSuffix(".jsonl"), ent.pointee.d_type == DT_REG {
          var info = stat()
          if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG {
            files.append((file, PlatformStat.modifiedTimestamp(info).seconds))
          }
        } else if buckets, name.hasPrefix("--"), name.hasSuffix("--"), ent.pointee.d_type == DT_DIR {
          visit(file, buckets: false)
        }
      }
    }
    visit(path, buckets: true)
    if remaining == 0 || ContinuousClock.now >= deadline {
      DiscoveryCoverage.incomplete()
    }
    let sorted = files.sorted { lhs, rhs in
      lhs.modified == rhs.modified ? lhs.path < rhs.path : lhs.modified > rhs.modified
    }
    return DiscoveryCoverage.bounded(sorted, to: 500).map(\.path)
  }
}

/// Metadata and bytes from the same opened regular file, including on a transcript cache hit.
struct PiSessionFile {
  struct Stamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: Int
    let seconds: Int
    let nanoseconds: Int

    init(_ info: stat) {
      device = info.st_dev
      inode = info.st_ino
      size = Int(info.st_size)
      let ctime = PlatformStat.changedTimestamp(info)
      seconds = ctime.seconds
      nanoseconds = ctime.nanoseconds
    }
  }

  private let handle: FileHandle
  let stamp: Stamp

  init?(_ path: String, cap: Int = PiSessionDirectory.maxFileBytes) {
    let fd = PlatformFile.openNoFollowAny(path, flags: O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
          info.st_nlink == 1, info.st_size > 0, info.st_size <= cap else { return nil }
    handle = file
    stamp = Stamp(info)
  }

  func read(headerOnly: Bool = false, until deadline: ContinuousClock.Instant = .now + .seconds(1)) -> Data? {
    let size = headerOnly ? min(stamp.size, 16385) : stamp.size
    var result = Data()
    while result.count < size, ContinuousClock.now < deadline {
      guard let chunk = try? handle.read(upToCount: min(size - result.count, 64 * 1024)), !chunk.isEmpty
      else { return nil }
      result.append(chunk)
    }
    var after = stat()
    guard result.count == size, fstat(handle.fileDescriptor, &after) == 0, stamp == Stamp(after) else { return nil }
    return result
  }
}
