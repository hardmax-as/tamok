import Foundation
import TamokProtocol

/// Pure parsers for the repo catalog (TAM-22). Every input is untrusted: output from git and SupaCode, and
/// the head of agent session files.
enum RepoCatalogParsers {
  /// `git worktree list --porcelain`: blocks of `worktree <path>`, `HEAD <sha>`, `branch refs/heads/<name>` or
  /// `detached`, separated by blank lines. The first block is the main checkout. Bare and prunable entries
  /// (their directory is gone) are dropped.
  static func worktrees(porcelain: String) -> [WorktreeEntry] {
    var result: [WorktreeEntry] = []
    var path: String?
    var branch: String?
    var skip = false
    var isFirst = true
    func flush() {
      defer {
        path = nil
        branch = nil
        skip = false
      }
      guard let current = path else { return }
      let main = isFirst
      isFirst = false
      guard !skip, current.hasPrefix("/"), current.count <= WireLimits.maxPathCharacters,
            result.count < WireLimits.maxWorktreesPerRepo else { return }
      result.append(WorktreeEntry(path: current, branch: branch.map(cap), isMain: main))
    }
    for line in porcelain.split(separator: "\n", omittingEmptySubsequences: false) {
      if line.isEmpty {
        flush()
      } else if line.hasPrefix("worktree ") {
        flush()
        path = String(line.dropFirst("worktree ".count))
      } else if line.hasPrefix("branch ") {
        let ref = line.dropFirst("branch ".count)
        branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : String(ref)
      } else if line == "bare" || line.hasPrefix("prunable") {
        skip = true
      }
    }
    flush()
    return result
  }

  /// The `cwd` of the first line in a Claude Code transcript head that has one (every user and assistant
  /// line carries it; metadata lines may not).
  static func claudeCwd(head: Data) -> String? {
    for object in JSONLines.objects(head, maxLineBytes: 256 * 1024) {
      if let cwd = object["cwd"] as? String, cwd.hasPrefix("/"), cwd.count <= WireLimits.maxPathCharacters {
        return cwd
      }
    }
    return nil
  }

  /// `supacode repo list`: one percent-encoded path per line, with a trailing slash.
  static func supacodeRepos(_ output: String) -> [String] {
    output.split(whereSeparator: \.isNewline).compactMap { line in
      let decoded = line.trimmingCharacters(in: .whitespaces).removingPercentEncoding ?? ""
      let path = decoded.count > 1 && decoded.hasSuffix("/") ? String(decoded.dropLast()) : decoded
      return path.hasPrefix("/") && path.count <= WireLimits.maxPathCharacters ? path : nil
    }
  }

  /// Temporary directories: agents' scratchpads, never quick entry points.
  static let temporaryPrefixes = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]

  /// Places that are never quick entry points: anything under `temporary`, the home directory itself and the
  /// root.
  static func isExcluded(_ path: String, home: String, temporary: [String] = temporaryPrefixes) -> Bool {
    let normalized = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    return normalized == "/" || normalized == home || temporary.contains { normalized.hasPrefix($0) }
      || temporary.contains { normalized + "/" == $0 }
  }

  /// True when a path component starts with a dot (`~/.cache/…`, `~/.claude/…`): tool state, not a place.
  static func isHidden(_ path: String) -> Bool {
    path.split(separator: "/").contains { $0.hasPrefix(".") }
  }

  /// The display name: the last path component.
  static func name(of path: String) -> String {
    cap((path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent)
  }

  static func cap(_ text: String) -> String {
    String(text.prefix(WireLimits.maxPathCharacters))
  }
}
