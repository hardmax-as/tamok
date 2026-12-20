#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

extension FileAccessPolicy {
  /// Only trusted session and temporary directories become roots. Keep both spellings for aliases such as /tmp.
  struct Root {
    let spelling: String
    let canonical: String
    let temporary: Bool

    func path(for lexical: String) -> String? {
      if FileAccessPolicy.isInside(lexical, canonical) {
        return lexical
      }
      guard FileAccessPolicy.isInside(lexical, spelling) else { return nil }
      return canonical + String(lexical.dropFirst(spelling.count))
    }

    func regularFile(_ path: String, attributes: stat) throws(Denial) -> Location {
      guard attributes.st_mode & S_IFMT == S_IFREG else { throw .notAFile }
      guard !temporary || attributes.st_uid == getuid() else { throw .outsideRoots }
      return Location(path: path, requiresOwnedFile: temporary, size: Int(attributes.st_size))
    }
  }

  /// Inspect each directory entry relative to its open parent. Check a link's destination against the root
  /// before touching that destination, even for metadata. Only the final preview read opens the regular file.
  func inspect(_ path: String, roots: [Root], remainingLinks: Int = 32) throws(Denial) -> Location {
    try checkName(path)
    guard let root = roots.first(where: { $0.path(for: path) != nil }), let canonical = root.path(for: path)
    else { throw .outsideRoots }
    try checkName(canonical)
    var directory = PlatformFile.openNoFollowAny(root.canonical, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard directory >= 0 else { throw Self.lookupError(errno) }
    defer { close(directory) }
    let parts = canonical.dropFirst(root.canonical.count).split(separator: "/")
    var parent = root.canonical
    for index in parts.indices {
      let name = String(parts[index])
      let info = try Self.attributes(of: name, in: directory)
      switch info.st_mode & S_IFMT {
      case S_IFLNK:
        guard remainingLinks > 0 else { throw .outsideRoots }
        let target = try Self.linkTarget(at: directory, name: name, parent: parent)
        let suffix = parts.dropFirst(index + 1).joined(separator: "/")
        return try inspect(Self.normalized(target + "/" + suffix), roots: roots, remainingLinks: remainingLinks - 1)
      case S_IFDIR:
        guard index != parts.count - 1 else { throw .notAFile }
        let next = openat(directory, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard next >= 0 else { throw Self.lookupError(errno) }
        close(directory)
        directory = next
        parent += "/" + name
      default:
        guard index == parts.count - 1 else { throw .notFound }
        return try root.regularFile(canonical, attributes: info)
      }
    }
    throw .notAFile
  }

  private static func attributes(of name: String, in directory: Int32) throws(Denial) -> stat {
    var info = stat()
    guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw lookupError(errno) }
    return info
  }

  private static func linkTarget(at directory: Int32, name: String, parent: String) throws(Denial) -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
    let count = readlinkat(directory, name, &buffer, Int(PATH_MAX))
    guard count > 0, count < Int(PATH_MAX), let link = String(validatingCString: buffer)
    else { throw .unreadable }
    return link.hasPrefix("/") ? link : parent + "/" + link
  }

  private static func lookupError(_ error: Int32) -> Denial {
    switch error {
    case ENOENT: .notFound
    case ELOOP, ENOTDIR: .outsideRoots
    default: .unreadable
    }
  }
}
