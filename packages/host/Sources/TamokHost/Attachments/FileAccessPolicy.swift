#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// A transcript may name files. Only the session worktree, its upload directory and named, owned temporary
/// files can be inspected. Admission by spelling precedes filesystem access to the requested target.
struct FileAccessPolicy: Sendable {
  enum Denial: Error, Equatable {
    case invalidPath
    case notFound
    /// A dotfile, key, keychain or credential file.
    case sensitive
    case outsideRoots
    case unreadable
    case notAFile

    var refusal: FilePreviewRefusal {
      switch self {
      case .invalidPath: .invalidPath
      case .notFound: .notFound
      case .sensitive: .sensitive
      case .outsideRoots: .outsideFolders
      case .unreadable: .unreadable
      case .notAFile: .notRegular
      }
    }

    var message: String {
      refusal.message
    }
  }

  struct Location {
    let path: String
    let requiresOwnedFile: Bool
    let size: Int
  }

  /// The home folder; its real path is used for `~/` and the root rule.
  var home: String
  /// Temporary folders whose files the session may name.
  var temporaryRoots: [String]

  init(home: String = NSHomeDirectory(), temporaryRoots: [String]? = nil) {
    self.home = home
    self.temporaryRoots = temporaryRoots ?? ["/tmp", "/private/tmp", NSTemporaryDirectory()]
  }

  static let keyExtensions: Set<String> = [
    "pem", "p8", "p12", "pfx", "key", "keychain", "keychain-db", "kdbx", "gpg", "ovpn", "jks", "keystore",
  ]

  /// Resolves `raw` to the real path of a file the phone may read, or throws why not.
  /// - Parameters:
  ///   - worktree: the session's worktree (or folder); relative paths are taken from here.
  ///   - attachments: the session's attachments folder on the host.
  ///   - mentioned: whether the session's transcript names this path (for temporary files).
  func resolve(
    _ raw: String,
    worktree: String?,
    attachments: String?,
    mentioned: (String) -> Bool
  ) throws(Denial) -> String {
    try locate(raw, worktree: worktree, attachments: attachments, mentioned: mentioned).path
  }

  func locate(
    _ raw: String,
    worktree: String?,
    attachments: String?,
    mentioned: (String) -> Bool
  ) throws(Denial) -> Location {
    guard let lexical = expanded(raw, base: worktree) else { throw .invalidPath }
    try checkName(lexical)
    var roots: [Root] = []
    for spelling in [worktree, attachments].compactMap(\.self) {
      if let canonical = acceptableRoot(spelling) {
        roots.append(Root(spelling: Self.normalized(spelling), canonical: canonical, temporary: false))
      }
    }
    let temporary = previewTemporaryRoots()
    let spellings = [raw, lexical] + temporary.compactMap { $0.path(for: lexical) }
    if spellings.contains(where: mentioned) {
      roots += temporary
    }
    return try inspect(lexical, roots: roots)
  }

  func previewTemporaryRoots() -> [Root] {
    temporaryRoots.compactMap { spelling in
      let normalized = Self.normalized(spelling)
      guard let canonical = Self.realPath(normalized) else { return nil }
      return Root(spelling: normalized, canonical: canonical, temporary: true)
    }
  }

  func expanded(_ raw: String, base: String?) -> String? {
    guard !raw.isEmpty, raw.utf8.count <= WireLimits.maxPathCharacters,
          !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
    if raw.hasPrefix("~/") {
      return Self.normalized(home + "/" + raw.dropFirst(2))
    }
    if raw.hasPrefix("/") {
      return Self.normalized(raw)
    }
    if let base, !raw.hasPrefix("~") {
      return Self.normalized(base + "/" + raw)
    }
    return nil
  }

  /// The root's real path, or nil when it may not be a root: `/`, the home folder or any folder holding it.
  func acceptableRoot(_ root: String) -> String? {
    guard root.hasPrefix("/"), let real = Self.realPath(Self.normalized(root)), real != "/" else { return nil }
    let realHome = Self.realPath(Self.normalized(home)) ?? home
    return Self.isInside(realHome, real) || realHome == real ? nil : real
  }

  /// Throws `sensitive` for a dot component, a key or keychain file, a credentials file or `Library/Keychains`.
  func checkName(_ path: String) throws(Denial) {
    let parts = path.lowercased().split(separator: "/")
    guard let name = parts.last.map(String.init) else { throw .invalidPath }
    let ext = (name as NSString).pathExtension
    if name.hasPrefix(".") || parts.contains(".ssh") || parts.contains(".aws") || parts.contains(".git")
      || parts.contains(where: { $0.hasPrefix(".env") || $0 == "keychains" })
      || name.hasPrefix("id_") || Self.keyExtensions.contains(ext) || name.contains(".keychain") || name
      .contains("credentials")
      || name.contains("secret") || name.hasPrefix("authorized_keys") || name.hasPrefix("known_hosts")
      || (Self.hasHiddenDirectory(path) && ["settings.json", "config.json"].contains(name))
    {
      throw .sensitive
    }
    if Self.hasHiddenDirectory(path) {
      throw .outsideRoots
    }
  }

  private static func hasHiddenDirectory(_ path: String) -> Bool {
    path.split(separator: "/").dropLast().contains { $0.hasPrefix(".") }
  }

  // MARK: Paths

  /// `path` without `.`, `..` or repeated slashes, by its spelling alone (no file system access).
  static func normalized(_ path: String) -> String {
    var parts: [Substring] = []
    for part in path.split(separator: "/") {
      switch part {
      case ".": continue
      case "..": _ = parts.popLast()
      default: parts.append(part)
      }
    }
    return "/" + parts.joined(separator: "/")
  }

  /// The real path with every symlink resolved, or nil when it does not exist.
  static func realPath(_ path: String) -> String? {
    guard let pointer = PlatformC.realpath(path, nil) else { return nil }
    defer { free(pointer) }
    return String(cString: pointer)
  }

  static func isInside(_ path: String, _ root: String) -> Bool {
    root == "/" ? path.hasPrefix("/") : path.hasPrefix(root + "/")
  }
}
