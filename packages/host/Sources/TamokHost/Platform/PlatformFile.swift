#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Cross-platform no-symlink path opening.
/// On Darwin, delegates to kernel `O_NOFOLLOW_ANY`; on Linux, walks every path component with `openat(..., O_NOFOLLOW)`
/// so symlinks in any intermediate or final component fail closed (`ELOOP`).
enum PlatformFile {
  static func openNoFollowAny(_ path: String, at dirfd: Int32 = AT_FDCWD, flags: Int32) -> Int32 {
    #if canImport(Darwin)
      if dirfd == AT_FDCWD {
        return PlatformC.open(path, flags | O_NOFOLLOW_ANY)
      }
      return openat(dirfd, path, flags | O_NOFOLLOW_ANY)
    #else
      return openNoFollowAnyWalk(path, at: dirfd, flags: flags)
    #endif
  }

  /// Component-by-component `openat(..., O_NOFOLLOW)` walk. Used on Linux and directly unit-tested on all platforms.
  static func openNoFollowAnyWalk(_ path: String, at dirfd: Int32 = AT_FDCWD, flags: Int32) -> Int32 {
    guard !path.isEmpty, !path.utf8.contains(0) else {
      errno = ENOENT
      return -1
    }
    let isAbsolute = path.hasPrefix("/")
    let trailingSlash = path.hasSuffix("/")
    let rawParts = path.split(separator: "/", omittingEmptySubsequences: true)
    let components = rawParts.filter { $0 != "." }

    if components.isEmpty {
      let target = isAbsolute ? "/" : "."
      let baseFD = isAbsolute ? AT_FDCWD : dirfd
      return openat(baseFD, target, flags | O_NOFOLLOW | O_DIRECTORY)
    }

    var currentFD: Int32
    var ownsCurrent: Bool
    if isAbsolute {
      currentFD = PlatformC.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
      guard currentFD >= 0 else { return -1 }
      ownsCurrent = true
    } else {
      currentFD = dirfd
      ownsCurrent = false
    }

    defer {
      if ownsCurrent, currentFD >= 0 {
        let saved = errno
        _ = PlatformC.close(currentFD)
        errno = saved
      }
    }

    for component in components.dropLast() {
      let next = openat(currentFD, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard next >= 0 else { return -1 }
      if ownsCurrent {
        _ = PlatformC.close(currentFD)
      }
      currentFD = next
      ownsCurrent = true
    }

    let finalFlags = flags | O_NOFOLLOW | (trailingSlash ? O_DIRECTORY : 0)
    return openat(currentFD, String(components.last ?? "."), finalFlags)
  }
}
