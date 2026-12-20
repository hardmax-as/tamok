import Foundation
import TamokProtocol

/// One catalog build: what the app sees, and where each logo lives (host-only, never sent).
public struct RepoCatalogReading: Equatable, Sendable {
  public var catalog: RepoCatalog
  /// Repo id → logo path relative to the repo root.
  public var logoPaths: [String: String]

  public init(catalog: RepoCatalog, logoPaths: [String: String] = [:]) {
    self.catalog = catalog
    self.logoPaths = logoPaths
  }
}

/// Builds the repo catalog (TAM-22) read-only from private, local sources (docs/versions/2026-11-28-repo-catalog.md):
/// - the cwd of Claude Code transcripts under `~/.claude/projects/` written in the last `maxAgeDays`;
/// - the cwd in the `session_meta` line of Codex rollouts under `~/.codex/sessions/` from the same window;
/// - SupaCode's repository list (`supacode repo list`, a read-only query of the running app) when installed.
/// Each place is mapped to its main repository with the worktree rule (`WorktreeResolver`); places outside git
/// stay folders. Worktrees come from `git worktree list --porcelain`. Nothing is written, nothing is fetched.
public actor RepoCatalogReader {
  public struct Configuration: Sendable {
    public var claudeDirectory: URL
    public var codexDirectory: URL
    /// The SupaCode CLI, or nil when it is not installed.
    public var supacodePath: String?
    /// Read-only check verifying that SupaCode is already running before invoking its CLI (calling `supacode`
    /// when the app is quit would auto-launch `/Applications/supacode.app`).
    public var isSupacodeRunning: @Sendable () -> Bool
    public var maxAgeDays: Int
    /// Folders outside git that only the agents' session files name are kept for a shorter window: agents run
    /// in many one-off folders. Folders SupaCode lists are always kept.
    public var folderMaxAgeDays: Int
    public var home: String
    public var git: String
    /// Places under these prefixes are left out (`RepoCatalogParsers.temporaryPrefixes`; tests pass none).
    public var temporaryPrefixes: [String]

    public init(
      claudeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude"),
      codexDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex"),
      supacodePath: String? = Configuration.findSupacode(),
      isSupacodeRunning: @escaping @Sendable () -> Bool = Configuration.defaultIsSupacodeRunning,
      maxAgeDays: Int = 30,
      folderMaxAgeDays: Int = 7,
      home: String = FileManager.default.homeDirectoryForCurrentUser.path,
      git: String = "/usr/bin/git",
      temporaryPrefixes: [String]? = nil
    ) {
      self.temporaryPrefixes = temporaryPrefixes ?? RepoCatalogParsers.temporaryPrefixes
      self.claudeDirectory = claudeDirectory
      self.codexDirectory = codexDirectory
      self.supacodePath = supacodePath
      self.isSupacodeRunning = isSupacodeRunning
      self.maxAgeDays = maxAgeDays
      self.folderMaxAgeDays = folderMaxAgeDays
      self.home = home
      self.git = git
    }

    public static func findSupacode() -> String? {
      let path = "/Applications/supacode.app/Contents/Resources/bin/supacode"
      return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// Checks SupaCode's per-user IPC socket directory (`/tmp/supacode-<uid>/pid-*`) without spawning a subprocess
    /// or launching `/Applications/supacode.app`.
    public static func defaultIsSupacodeRunning() -> Bool {
      #if os(macOS)
        let directory = "/tmp/supacode-\(geteuid())"
        return UnixSocket.listening(in: directory).contains { path in
          URL(fileURLWithPath: path).lastPathComponent.hasPrefix("pid-")
        }
      #else
        return false
      #endif
    }
  }

  private let configuration: Configuration
  private let runner: any CommandRunner
  private let resolver: WorktreeResolver
  private let codex: CodexEnricher
  /// A Claude project directory's cwd never changes (the directory is named after it): read once per directory.
  private var claudeCwds: [String: String] = [:]
  /// Places git said are outside any repository (`WorktreeResolver` caches only hits), forgotten after an hour so
  /// a later `git init` shows up.
  private var notGit: Set<String> = []
  private var notGitSince = Date.distantPast

  public init(configuration: Configuration = Configuration(), runner: any CommandRunner) {
    self.configuration = configuration
    self.runner = runner
    resolver = WorktreeResolver(runner: runner, git: configuration.git)
    codex = CodexEnricher(configuration: .init(baseDirectory: configuration.codexDirectory))
  }

  public func read(now: Date) async -> RepoCatalogReading {
    let since = now.addingTimeInterval(-Double(configuration.maxAgeDays) * 86400)
    var places: [String: Place] = [:]
    func see(_ path: String, _ date: Date?, supacode: Bool = false) {
      var place = places[path] ?? Place()
      place.seen = [place.seen, date].compactMap(\.self).max()
      place.listedBySupacode = place.listedBySupacode || supacode
      places[path] = place
    }
    for (path, date) in claudePlaces(since: since) {
      see(path, date)
    }
    for rollout in await codex.recentRollouts(since: since) {
      see(rollout.meta.cwd, rollout.modified)
    }
    for path in await supacodePlaces() {
      see(path, nil, supacode: true)
    }
    return await build(places: places, now: now)
  }

  struct Place {
    var seen: Date?
    var listedBySupacode = false
  }

  private func build(places: [String: Place], now: Date) async -> RepoCatalogReading {
    let entries = await entries(places: places, now: now)
    let kept = entries.values.sorted { lhs, rhs in
      switch (lhs.lastSeenAt, rhs.lastSeenAt) {
      case let (left?, right?) where left != right: left > right
      case (.some, nil): true
      case (nil, .some): false
      default: lhs.id < rhs.id
      }
    }.prefix(WireLimits.maxRepos)
    var repos: [RepoEntry] = []
    var logoPaths: [String: String] = [:]
    for var entry in kept {
      if entry.kind == .git {
        entry.worktrees = await worktrees(root: entry.id)
        if let found = RepoLogoFinder.find(root: entry.id) {
          entry.logo = found.info
          logoPaths[entry.id] = found.path
        }
      }
      repos.append(entry)
    }
    return RepoCatalogReading(catalog: RepoCatalog(repos: repos, asOf: now), logoPaths: logoPaths)
  }

  /// Each existing place mapped to its main repository, or kept as a folder; keyed by entry id.
  private func entries(places: [String: Place], now: Date) async -> [String: RepoEntry] {
    if now.timeIntervalSince(notGitSince) > 3600 {
      notGit = []
      notGitSince = now
    }
    let folderSince = now.addingTimeInterval(-Double(configuration.folderMaxAgeDays) * 86400)
    var entries: [String: RepoEntry] = [:]
    for (path, place) in places where !excluded(path) {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
        continue
      }
      let root = notGit.contains(path) ? nil : await resolver.repoRoot(cwd: path)
      if root == nil {
        notGit.insert(path)
        // One-off folders from session files: recent ones only, never hidden ones (`~/.cache/…`).
        let recent = (place.seen ?? .distantPast) >= folderSince
        guard place.listedBySupacode || (recent && !RepoCatalogParsers.isHidden(path)) else { continue }
      }
      let id = root ?? path
      guard !excluded(id) else { continue }
      var entry = entries[id]
        ?? RepoEntry(id: id, name: RepoCatalogParsers.name(of: id), kind: root == nil ? .folder : .git)
      entry.lastSeenAt = [entry.lastSeenAt, place.seen].compactMap(\.self).max()
      entries[id] = entry
    }
    return entries
  }

  private func excluded(_ path: String) -> Bool {
    RepoCatalogParsers.isExcluded(path, home: configuration.home, temporary: configuration.temporaryPrefixes)
  }

  /// `~/.claude/projects/<slug>/*.jsonl`: the newest transcript per project directory, when it was written
  /// after `since`; its cwd from the first line that has one (a capped head read).
  private func claudePlaces(since: Date) -> [(String, Date)] {
    let projects = configuration.claudeDirectory.appending(path: "projects").path
    let directories = ((try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []).prefix(2000)
    var result: [(String, Date)] = []
    for directory in directories where !directory.hasPrefix(".") {
      let folder = projects + "/" + directory
      let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
        .filter { $0.hasSuffix(".jsonl") }
        .prefix(5000)
      let newest = files
        .compactMap { name in BoundedFile.stat(folder + "/" + name).map { (name, $0.modified) } }
        .max { $0.1 < $1.1 }
      guard let newest, newest.1 >= since else { continue }
      if claudeCwds[folder] == nil,
         let head = BoundedFile.head(folder + "/" + newest.0, maxBytes: 128 * 1024),
         let cwd = RepoCatalogParsers.claudeCwd(head: head)
      {
        claudeCwds[folder] = cwd
      }
      if let cwd = claudeCwds[folder] {
        result.append((cwd, newest.1))
      }
    }
    return result
  }

  private func supacodePlaces() async -> [String] {
    guard let supacode = configuration.supacodePath, configuration.isSupacodeRunning() else { return [] }
    let request = CommandRequest(
      supacode, ["repo", "list", "--timeout", "3"], timeout: .seconds(5), maxOutputBytes: 256 * 1024
    )
    guard let result = try? await runner.run(request), result.status == 0 else { return [] }
    return RepoCatalogParsers.supacodeRepos(result.stdoutString)
  }

  private func worktrees(root: String) async -> [WorktreeEntry]? {
    let request = CommandRequest(
      configuration.git, ["-C", root, "worktree", "list", "--porcelain"],
      timeout: .seconds(2),
      maxOutputBytes: 256 * 1024,
      environment: GitEnvironment.make(["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"]),
      inheritsEnvironment: false
    )
    guard let result = try? await runner.run(request), result.status == 0, !result.truncated else { return nil }
    let list = RepoCatalogParsers.worktrees(porcelain: result.stdoutString)
    return list.isEmpty ? nil : list
  }
}
