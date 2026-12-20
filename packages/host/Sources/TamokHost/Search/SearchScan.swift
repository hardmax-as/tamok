import Foundation
import TamokProtocol

/// Actor-confined cursor. Each step visits one directory entry, reconciles one bounded file or removes one stale row.
final class SearchScan {
  typealias Place = (tree: String, project: String)
  enum Step {
    case enumerating, finished
    case file(URL, StartAgent)
    case obsolete(String, AgentSearchIndex.Cursor)
  }

  private let home: URL
  private let names: [String: String]
  private let places: [Place]
  var previous: [String: AgentSearchIndex.Cursor] = [:]
  private var roots: [(String, StartAgent)] = [(".codex/sessions", .codex), (".claude/projects", .claude)]
  private var iterator: FileManager.DirectoryEnumerator?
  private var agent = StartAgent.claude
  private var visited = 0
  private var candidates: [(URL, Date)] = []
  private var pending: [URL] = []
  private let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]

  init(home: URL, db: SearchDatabase, repos: [RepoEntry]) throws {
    self.home = home
    places = repos.flatMap { repo in
      ([repo.id] + (repo.worktrees ?? []).map(\.path)).map { ($0, repo.id) }
    }.sorted { $0.tree.count > $1.tree.count }
    names = BoundedFile.open(beneath: home, file: home.appending(path: ".codex/session_index.jsonl")) {
      $0.tail(maxBytes: 1024 * 1024)
    }.map(CodexParsers.index) ?? [:]
    try db.rows("SELECT path,rowid,cursor,session,folder,worktree,project,catalogTitle FROM files") {
      previous[$0[0]] = AgentSearchIndex.Cursor(row: $0)
    }
  }

  func title(for id: String, agent: StartAgent) -> String {
    guard agent == .codex, let value = names[id] else { return "" }
    return SearchTranscript.capped(value, bytes: 256).oneLine(limit: 120)
  }

  func place(_ folder: String) -> Place {
    places.first { folder == $0.tree || folder.hasPrefix($0.tree + "/") }
      ?? (folder, WorktreeResolver.strippedWorktree(folder) ?? folder)
  }

  func next() -> Step {
    if let file = pending.last {
      return .file(file, agent)
    }
    if let iterator {
      if visited < 10000, let file = iterator.nextObject() as? URL {
        visited += 1
        consider(file, iterator: iterator)
      } else {
        self.iterator = nil
        pending = candidates.sorted { $0.1 == $1.1 ? $0.0.path < $1.0.path : $0.1 > $1.1 }
          .prefix(1024).map(\.0).reversed()
        candidates.removeAll()
      }
      return .enumerating
    }
    if let (root, nextAgent) = roots.popLast() {
      agent = nextAgent
      visited = 0
      iterator = FileManager.default.enumerator(
        at: home.appending(path: root),
        includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      )
      return .enumerating
    }
    if let (path, cursor) = previous.first {
      return .obsolete(path, cursor)
    }
    return .finished
  }

  func accept(_ file: URL) {
    pending.removeLast()
    previous.removeValue(forKey: file.path)
  }

  private func consider(_ file: URL, iterator: FileManager.DirectoryEnumerator) {
    guard let values = try? file.resourceValues(forKeys: keys) else { return }
    if values.isSymbolicLink == true || file.lastPathComponent == "subagents" {
      iterator.skipDescendants()
      return
    }
    guard values.isRegularFile == true, file.pathExtension == "jsonl" else { return }
    switch agent {
    case .claude:
      guard iterator.level == 2, UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil else { return }
    case .codex:
      guard file.lastPathComponent.hasPrefix("rollout-"),
            CodexParsers.threadID(fromRolloutName: file.lastPathComponent) != nil else { return }
    default: return
    }
    candidates.append((file, values.contentModificationDate ?? .distantPast))
  }
}
