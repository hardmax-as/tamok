import Darwin
import Foundation

/// Low-level fail-closed POSIX file descriptor helpers for `LocalWorktreeFileCopy`.
nonisolated enum LocalWorktreeFileIO {
  enum StreamResult {
    case copied(Int64)
    case exceededLimit
    case ioError
  }

  /// Walks `components` hop-by-hop from `rootPath` with `O_NOFOLLOW | O_DIRECTORY`, failing closed on any symlink.
  static func openDirectoryChain(rootPath: String, components: [String], createMissing: Bool) -> Int32? {
    var currentFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard currentFD >= 0 else { return nil }
    for component in components {
      var nextFD = openat(currentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      if nextFD < 0, createMissing, errno == ENOENT {
        if mkdirat(currentFD, component, 0o755) != 0, errno != EEXIST {
          close(currentFD)
          return nil
        }
        nextFD = openat(currentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard nextFD >= 0 else {
        close(currentFD)
        return nil
      }
      close(currentFD)
      currentFD = nextFD
    }
    return currentFD
  }

  enum CloneResult: Equatable {
    case cloned
    case alreadyExists
    case unsupported
  }

  /// Attempts an instant APFS copy-on-write clone (`clonefileat` with `CLONE_NOFOLLOW`, never overwriting
  /// an existing destination). Falls back to `.unsupported` on cross-volume or non-APFS filesystems.
  static func cloneRegularFile(
    srcParentFD: Int32,
    srcName: String,
    destParentFD: Int32,
    destName: String
  ) -> CloneResult {
    let status = srcName.withCString { srcPtr in
      destName.withCString { destPtr in
        clonefileat(srcParentFD, srcPtr, destParentFD, destPtr, UInt32(CLONE_NOFOLLOW))
      }
    }
    if status == 0 {
      return .cloned
    }
    return errno == EEXIST ? .alreadyExists : .unsupported
  }

  /// Streams bytes from `srcFD` to `destFD`, stopping with `.exceededLimit` if total bytes would surpass `limit`.
  static func streamFile(from srcFD: Int32, to destFD: Int32, limit: Int64) -> StreamResult {
    var buffer = [UInt8](repeating: 0, count: 65536)
    var totalWritten: Int64 = 0
    while true {
      let bytesRead = read(srcFD, &buffer, buffer.count)
      if bytesRead == 0 {
        return .copied(totalWritten)
      }
      if bytesRead < 0 {
        if errno == EINTR {
          continue
        }
        return .ioError
      }
      if totalWritten + Int64(bytesRead) > limit {
        return .exceededLimit
      }
      var offset = 0
      while offset < bytesRead {
        let written = buffer.withUnsafeBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return write(destFD, base.advanced(by: offset), bytesRead - offset)
        }
        if written < 0 {
          if errno == EINTR {
            continue
          }
          return .ioError
        }
        offset += written
      }
      totalWritten += Int64(bytesRead)
    }
  }

  static func readlinkAt(parentFD: Int32, name: String) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let count = readlinkat(parentFD, name, &buffer, buffer.count)
    guard count > 0, count < buffer.count else { return nil }
    let bytes = buffer.prefix(count).map(UInt8.init(bitPattern:))
    return String(bytes: bytes, encoding: .utf8)
  }

  static func canonicalRealPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
