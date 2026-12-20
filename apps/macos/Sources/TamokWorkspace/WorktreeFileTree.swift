import Darwin
import Foundation
import TamokClient

/// Git status badge shown on files and propagated to parent folders in the Files Inspector (TAM-240).
nonisolated enum FileGitBadge: String, Equatable, Sendable {
  case added = "A"
  case modified = "M"
  case deleted = "D"

  var accessibilityName: String {
    switch self {
    case .added: "Added"
    case .modified: "Modified"
    case .deleted: "Deleted"
    }
  }

  /// Folder propagation precedence: Modified > Added > Deleted.
  func merged(with other: Self) -> Self {
    if self == .modified || other == .modified {
      return .modified
    }
    if self == .added || other == .added {
      return .added
    }
    return .deleted
  }
}

/// Parsed output of `git status --porcelain=v1 -z --ignored=matching`.
nonisolated struct GitWorktreeStatus: Equatable, Sendable {
  static let maxEntries = 10000

  let fileStatuses: [String: FileGitBadge]
  let folderStatuses: [String: FileGitBadge]
  let ignoredPaths: Set<String>

  static let empty = Self(fileStatuses: [:], folderStatuses: [:], ignoredPaths: [])

  func badge(for relativePath: String, isDirectory: Bool) -> FileGitBadge? {
    if isDirectory {
      return folderStatuses[relativePath] ?? fileStatuses[relativePath]
    }
    return fileStatuses[relativePath]
  }

  func isIgnored(_ relativePath: String) -> Bool {
    if ignoredPaths.contains(relativePath) {
      return true
    }
    var current = relativePath
    while let slash = current.lastIndex(of: "/") {
      current = String(current[..<slash])
      if ignoredPaths.contains(current) {
        return true
      }
    }
    return false
  }

  /// Parses NUL-delimited porcelain v1 output, propagating statuses up every parent folder.
  static func parse(_ data: Data) -> Self {
    let fields = data.split(separator: 0, omittingEmptySubsequences: false)
    var files: [String: FileGitBadge] = [:]
    var folders: [String: FileGitBadge] = [:]
    var ignored: Set<String> = []
    var index = 0
    var processed = 0
    while index < fields.count, processed < maxEntries {
      let raw = fields[index]
      index += 1
      guard raw.count >= 4, let entry = String(bytes: raw, encoding: .utf8) else { continue }
      let chars = Array(entry.prefix(3))
      guard chars.count == 3, chars[2] == " " else { continue }
      let x = chars[0]
      let y = chars[1]
      if x == "R" || x == "C" || y == "R" || y == "C" {
        // Rename/copy emits a second NUL-terminated original path immediately after the new path.
        index += 1
      }
      var path = String(entry.dropFirst(3))
      while path.hasSuffix("/") {
        path.removeLast()
      }
      guard !path.isEmpty, !path.hasPrefix("/") else { continue }
      processed += 1
      if x == "!", y == "!" {
        ignored.insert(path)
        continue
      }
      guard let badge = badgeFor(index: x, worktree: y) else { continue }
      files[path] = files[path].map { $0.merged(with: badge) } ?? badge
      propagate(badge, from: path, into: &folders)
    }
    return Self(fileStatuses: files, folderStatuses: folders, ignoredPaths: ignored)
  }

  private static func badgeFor(index x: Character, worktree y: Character) -> FileGitBadge? {
    if x == "?", y == "?" {
      return .added
    }
    if x == "D" || y == "D" {
      return .deleted
    }
    if x == "M" || y == "M" || x == "R" || y == "R" || x == "C" || y == "C"
      || x == "T" || y == "T" || x == "U" || y == "U"
    {
      return .modified
    }
    if x == "A" || y == "A" {
      return .added
    }
    return nil
  }

  private static func propagate(_ badge: FileGitBadge, from path: String, into folders: inout [String: FileGitBadge]) {
    var current = path
    while let slash = current.lastIndex(of: "/") {
      current = String(current[..<slash])
      folders[current] = folders[current].map { $0.merged(with: badge) } ?? badge
    }
  }
}

/// One row in a directory listing of a local worktree.
nonisolated struct WorktreeFileEntry: Identifiable, Equatable, Sendable {
  let relativePath: String
  let name: String
  let isDirectory: Bool
  let isSymlink: Bool
  let escapesRoot: Bool
  let isDeleted: Bool

  var id: String {
    relativePath
  }

  var canExpand: Bool {
    isDirectory && !escapesRoot && !isDeleted
  }

  var canPreview: Bool {
    !isDirectory && !escapesRoot && !isDeleted
  }
}

/// One lazily loaded directory listing, capped to keep huge repositories instant.
nonisolated struct WorktreeDirectoryPage: Equatable, Sendable {
  let entries: [WorktreeFileEntry]
  let truncatedCount: Int
}

/// Safe read-only preview of a worktree file.
nonisolated enum WorktreeFilePreview: Equatable, Sendable {
  case text(content: String, truncated: Bool, size: Int64)
  case binary(size: Int64)
  case refused(String)

  static let defaultMaxBytes = 64 * 1024

  @concurrent static func read(
    relativePath: String, root: String, maxBytes: Int = defaultMaxBytes
  ) async -> Self {
    readSync(relativePath: relativePath, root: root, maxBytes: maxBytes)
  }

  static func readSync(relativePath: String, root: String, maxBytes: Int = defaultMaxBytes) -> Self {
    guard let resolvedRoot = WorktreeDirectoryReader.strictRealpath(root),
          let full = WorktreeDirectoryReader.containedPath(relativePath: relativePath, resolvedRoot: resolvedRoot)
    else {
      return .refused("This path points outside the worktree.")
    }
    let fd = open(full, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return .refused("File could not be opened.") }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      return .refused("Only regular files can be previewed.")
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    let limit = max(1, maxBytes)
    guard let bytes = try? handle.read(upToCount: limit + 1) else {
      return .refused("File could not be read.")
    }
    let truncated = bytes.count > limit
    var sample = truncated ? bytes.prefix(limit) : bytes[...]
    if sample.prefix(8192).contains(0) {
      return .binary(size: info.st_size)
    }
    if truncated {
      // Drop at most 3 trailing bytes if truncation split a multi-byte UTF-8 scalar.
      for drop in 0 ... min(3, sample.count) {
        let candidate = sample.dropLast(drop)
        if let decoded = String(bytes: candidate, encoding: .utf8) {
          return .text(content: VTSanitizer.plainText(decoded), truncated: true, size: info.st_size)
        }
      }
      return .binary(size: info.st_size)
    }
    guard let decoded = String(bytes: sample, encoding: .utf8) else {
      return .binary(size: info.st_size)
    }
    return .text(content: VTSanitizer.plainText(decoded), truncated: false, size: info.st_size)
  }
}

/// Bounded, symlink-safe filesystem & git status reader for a local worktree.
nonisolated enum WorktreeDirectoryReader {
  static let defaultMaxEntries = 250

  static func strictRealpath(_ path: String) -> String? {
    guard path.hasPrefix("/"), let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  static func isWithinRoot(_ candidatePath: String, resolvedRoot: String) -> Bool {
    guard let resolved = strictRealpath(candidatePath) else { return false }
    return resolved == resolvedRoot || resolved.hasPrefix(resolvedRoot + "/")
  }

  /// Resolves a relative path within `resolvedRoot`, refusing traversal and symlinks escaping the root.
  static func containedPath(relativePath: String, resolvedRoot: String) -> String? {
    guard !relativePath.hasPrefix("/"), !relativePath.contains("\0") else { return nil }
    let components = relativePath.split(separator: "/")
    guard !components.contains(".."), !components.contains(".") else { return nil }
    let candidate = relativePath.isEmpty ? resolvedRoot : resolvedRoot + "/" + relativePath
    guard let resolved = strictRealpath(candidate),
          resolved == resolvedRoot || resolved.hasPrefix(resolvedRoot + "/")
    else { return nil }
    return resolved
  }

  @concurrent static func gitStatus(root: String) async -> GitWorktreeStatus {
    guard let resolvedRoot = strictRealpath(root), LocalRepositories.directoryExists(resolvedRoot) else {
      return .empty
    }
    let bytes = LocalCommand.read(
      "/usr/bin/git",
      [
        "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
        "-C", resolvedRoot, "status", "--porcelain=v1", "-z", "--ignored=matching",
      ],
      timeout: .seconds(4), maxBytes: 2 * 1024 * 1024
    )
    return bytes.map(GitWorktreeStatus.parse) ?? .empty
  }

  @concurrent static func list(
    relativePath: String, root: String, status: GitWorktreeStatus, maxEntries: Int = defaultMaxEntries
  ) async -> WorktreeDirectoryPage {
    listSync(relativePath: relativePath, root: root, status: status, maxEntries: maxEntries)
  }

  static func listSync(
    relativePath: String, root: String, status: GitWorktreeStatus, maxEntries: Int = defaultMaxEntries
  ) -> WorktreeDirectoryPage {
    guard let resolvedRoot = strictRealpath(root),
          let directory = containedPath(relativePath: relativePath, resolvedRoot: resolvedRoot)
    else {
      return WorktreeDirectoryPage(entries: [], truncatedCount: 0)
    }
    let url = URL(fileURLWithPath: directory, isDirectory: true)
    let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
    let urls = (try? FileManager.default.contentsOfDirectory(
      at: url, includingPropertiesForKeys: keys, options: []
    )) ?? []
    var items: [WorktreeFileEntry] = []
    var seenNames: Set<String> = []
    for child in urls {
      let name = child.lastPathComponent
      if name == ".git" || name.isEmpty {
        continue
      }
      seenNames.insert(name)
      let values = try? child.resourceValues(forKeys: Set(keys))
      let isSymlink = values?.isSymbolicLink == true
      let childRelative = relativePath.isEmpty ? name : relativePath + "/" + name
      let escapes = isSymlink && !isWithinRoot(child.path, resolvedRoot: resolvedRoot)
      let isDir = !escapes && (values?.isDirectory == true)
      items.append(WorktreeFileEntry(
        relativePath: childRelative, name: name, isDirectory: isDir,
        isSymlink: isSymlink, escapesRoot: escapes, isDeleted: false
      ))
    }
    appendDeletedEntries(relativePath: relativePath, status: status, seen: seenNames, into: &items)
    items.sort(by: sortOrder)
    let cap = max(1, maxEntries)
    let truncated = max(0, items.count - cap)
    return WorktreeDirectoryPage(entries: Array(items.prefix(cap)), truncatedCount: truncated)
  }

  private static func appendDeletedEntries(
    relativePath: String, status: GitWorktreeStatus, seen: Set<String>, into items: inout [WorktreeFileEntry]
  ) {
    let prefix = relativePath.isEmpty ? "" : relativePath + "/"
    for (path, badge) in status.fileStatuses where badge == .deleted {
      guard path.hasPrefix(prefix) else { continue }
      let remainder = path.dropFirst(prefix.count)
      guard !remainder.isEmpty, !remainder.contains("/") else { continue }
      let name = String(remainder)
      guard !seen.contains(name) else { continue }
      items.append(WorktreeFileEntry(
        relativePath: path, name: name, isDirectory: false,
        isSymlink: false, escapesRoot: false, isDeleted: true
      ))
    }
  }

  private static func sortOrder(_ lhs: WorktreeFileEntry, _ rhs: WorktreeFileEntry) -> Bool {
    if lhs.isDirectory != rhs.isDirectory {
      return lhs.isDirectory
    }
    let cmp = lhs.name.localizedStandardCompare(rhs.name)
    if cmp != .orderedSame {
      return cmp == .orderedAscending
    }
    return lhs.name < rhs.name
  }
}
