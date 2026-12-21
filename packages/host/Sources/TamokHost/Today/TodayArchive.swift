#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Reads the two agents' record trees. The fixture host and in-memory trackers never construct this reader.
actor TodayArchive {
  struct File: Sendable {
    let url: URL
    let id: UUID
    let agent: AgentKind
    let modified: Date
  }

  struct Record: Sendable {
    let key: String
    let agent: String
    let repo: String?
    let intervals: [TodayLedger.Interval]
  }

  let claudeProjects: URL
  let codexSessions: URL
  private var index: [UUID: File] = [:]

  init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
    claudeProjects = home.appending(path: ".claude/projects")
    codexSessions = home.appending(path: ".codex/sessions")
  }

  static func key(_ id: UUID) -> String {
    TodayTracker.key(id.uuidString.lowercased())
  }

  struct Backfill: Sendable {
    var record: Record?
    var incomplete = false
  }

  func files(since midnight: Date) -> (files: [File], incomplete: Bool) {
    var files: [File] = []
    let claudeIncomplete = scan(claudeProjects, agent: .claude, since: midnight, into: &files)
    let codexIncomplete = scan(codexSessions, agent: .codex, since: midnight, into: &files)
    files.sort { $0.modified > $1.modified }
    index = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return (Array(files.prefix(256)), claudeIncomplete || codexIncomplete || files.count > 256)
  }

  private func scan(_ root: URL, agent: AgentKind, since midnight: Date, into files: inout [File]) -> Bool {
    var info = stat()
    guard lstat(root.path, &info) == 0 else { return errno != ENOENT }
    let keys: Set<URLResourceKey> = [
      .isDirectoryKey,
      .isRegularFileKey,
      .isSymbolicLinkKey,
      .contentModificationDateKey,
    ]
    var incomplete = false
    guard let walk = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles],
      errorHandler: { _, _ in
        incomplete = true
        return true
      }
    ) else { return true }
    let deadline = ContinuousClock.now + .seconds(3)
    var remaining = 20000
    for case let url as URL in walk.prefix(remaining) {
      guard !Task.isCancelled, ContinuousClock.now < deadline else { return true }
      remaining -= 1
      guard let attr = try? url.resourceValues(forKeys: keys) else {
        incomplete = true
        walk.skipDescendants()
        continue
      }
      if attr.isSymbolicLink == true || (attr.isDirectory == true && agent == .claude && walk.level >= 2) {
        walk.skipDescendants()
        continue
      }
      guard attr.isRegularFile == true, url.pathExtension == "jsonl", let mtime = attr.contentModificationDate,
            mtime >= midnight else { continue }
      let raw = agent == .claude ? url.deletingPathExtension().lastPathComponent :
        CodexParsers.threadID(fromRolloutName: url.lastPathComponent)
      guard let raw, let id = UUID(uuidString: raw) else { continue }
      files.append(File(url: url, id: id, agent: agent, modified: mtime))
    }
    return remaining == 0 || incomplete
  }

  func read(_ id: UUID, since midnight: Date) -> Backfill {
    if let file = index[id] {
      return read(file)
    }
    let scan = files(since: midnight)
    var result = index[id].map(read) ?? Backfill()
    result.incomplete = result.incomplete || scan.incomplete
    return result
  }

  func read(_ file: File) -> Backfill {
    let fd = open(file.url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return Backfill(incomplete: true) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return Backfill(incomplete: true) }
    guard info.st_size > 0 else { return Backfill() }
    let cap = 8 * 1024 * 1024
    let fileSize = Int(info.st_size)
    let offset = max(0, fileSize - cap)
    let head = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
    guard (try? handle.seek(toOffset: UInt64(offset))) != nil, var data = try? handle.read(upToCount: cap)
    else { return Backfill(incomplete: true) }
    let shortRead = data.count < fileSize - offset
    if offset > 0 {
      let start = data.range(of: Data([10]))?.upperBound ?? data.endIndex
      data = data[start...]
    }
    let tail = TodayTurns.parse(data, agent: file.agent, sessionID: file.id)
    var intervals = tail.intervals
    if offset > 0 {
      intervals += TodayTurns.parse(head, agent: file.agent, sessionID: file.id).intervals
    }
    let incomplete = offset > 0 || shortRead || tail.incomplete
    guard !intervals.isEmpty else { return Backfill(incomplete: incomplete) }
    let first = head.prefix(while: { $0 != 10 })
    let cwd: String? = switch file.agent {
    case .codex: CodexParsers.sessionMeta(Data(first))?.cwd
    case .claude: head.split(separator: 10, maxSplits: 256).prefix(256).lazy
      .compactMap { JSONLines.object(Data($0))?["cwd"] as? String }.first
    case .opencode, .gemini, .pi, .kimi: nil
    }
    let repo = cwd.flatMap(Self.repoName)
    let record = Record(key: Self.key(file.id), agent: file.agent.rawValue, repo: repo, intervals: intervals)
    return Backfill(record: record, incomplete: incomplete)
  }

  /// Use the path as a label only. Opening a directory named inside a transcript is outside the record read.
  static func repoName(_ cwd: String) -> String? {
    guard cwd.hasPrefix("/") else { return nil }
    if let layout = cwd.range(of: "/.supacode/repos/") {
      return cwd[layout.upperBound...].split(separator: "/").first.map(String.init)
    }
    return ((WorktreeResolver.strippedWorktree(cwd) ?? cwd) as NSString).lastPathComponent
  }
}
