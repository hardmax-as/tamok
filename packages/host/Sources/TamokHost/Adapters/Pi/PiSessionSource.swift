#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

/// A session file supplies history. An independently leased extension report supplies live status.
actor PiSessionSource: SessionSource {
  nonisolated let id = "pi"
  private let directory: @Sendable () -> PiSessionDirectory?
  private let catalog: @Sendable () async -> [RepoEntry]
  private let status: @Sendable () -> PiStatusDirectory?
  private var records: [String: (path: String, header: PiHistory.Header)] = [:]

  /// Keep only the last requested page. Validate its descriptor and stamp on every subscription poll.
  private struct Page {
    let key: String
    let stamp: PiSessionFile.Stamp
    let limit: Int
    let entries: [TranscriptEntry]
  }

  private var page: Page?

  init(
    directory: @escaping @Sendable () -> PiSessionDirectory?,
    status: @escaping @Sendable () -> PiStatusDirectory? = { nil },
    catalog: @escaping @Sendable () async -> [RepoEntry] = { [] }
  ) {
    self.status = status
    self.directory = directory
    self.catalog = catalog
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }

  func discover() async throws -> [SessionSummary] {
    let reports = status()?.reports() ?? [:]
    let stored = await historyRows()
    return Self.withStatus(reports, stored: stored)
  }

  private func historyRows() async -> [SessionSummary] {
    guard let directory = directory() else { records.removeAll(); page = nil; return [] }
    let repos = await catalog()
    let deadline = ContinuousClock.now + .seconds(1)
    var next: [String: (path: String, header: PiHistory.Header)] = [:]
    var rows: [SessionSummary] = []
    var remainingBytes = WireLimits.maxFrameBytes / 4
    let encoder = WireCoding.wireEncoder()
    for file in directory.files(until: deadline - .milliseconds(500)) {
      guard ContinuousClock.now < deadline else { DiscoveryCoverage.incomplete(); break }
      guard let head = PiSessionFile(file)?.read(headerOnly: true, until: deadline),
            let header = PiHistory.Header.read(head),
            let date = ISODate.parse(header.timestamp) else { DiscoveryCoverage.incomplete(); continue }
      let identity = file.dropFirst(directory.path.count + 1) + "\0" + header.id
      let key = "pi:" + SHA256.hash(data: Data(identity.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
      let mapping = Self.worktree(header.cwd, in: repos)
      let folder = (header.cwd as NSString).lastPathComponent.oneLine(limit: 140)
      let row = SessionSummary(
        id: key,
        title: "Pi history · \(folder) · \(header.id.prefix(16))",
        agent: "pi", agentSessionID: header.id, source: id, cwd: header.cwd,
        state: .unknown, statusSource: .stateFile, updatedAt: date, repoRoot: mapping?.0, branch: mapping?.1,
        capabilities: [.readTranscript]
      )
      guard let bytes = try? encoder.encode(row).count,
            bytes + 128 <= remainingBytes else { DiscoveryCoverage.incomplete(); continue }
      remainingBytes -= bytes + 128
      next[key] = (file, header)
      rows.append(row)
    }
    records = next
    return rows
  }

  private static func withStatus(_ reports: [String: PiStatusReport], stored: [SessionSummary])
    -> [SessionSummary]
  {
    guard !reports.isEmpty else { return stored }
    let archives = Dictionary(grouping: stored, by: \.agentSessionID)
    var joined: Set<String> = []
    var live: [SessionSummary] = []
    for (native, report) in reports.sorted(by: { $0.key < $1.key }) {
      if let matches = archives[native], matches.count == 1, var row = matches.first {
        row.state = report.state
        row.statusSource = .hook
        row.updatedAt = report.date
        row.title = row.title.replacingOccurrences(of: "Pi history · ", with: "Pi · ", options: .anchored)
        live.append(row)
        joined.insert(row.id)
      } else {
        let digest = SHA256.hash(data: Data(native.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        live.append(SessionSummary(
          id: "pi:live-" + digest, title: "Pi · " + native.prefix(16), agent: "pi", agentSessionID: native,
          source: "pi", cwd: nil, state: report.state, statusSource: .hook,
          updatedAt: report.date, capabilities: []
        ))
      }
    }
    // Keep live reports first within the same discovery and wire budgets as stored history.
    var bytes = WireLimits.maxFrameBytes / 4
    let encoder = WireCoding.wireEncoder()
    return (live + stored.filter { !joined.contains($0.id) }).filter {
      guard let size = try? encoder.encode($0).count, size + 128 <= bytes else { return false }
      bytes -= size + 128
      return true
    }
  }

  /// Join against folders the host already knows. The header cannot direct a filesystem or git lookup.
  private static func worktree(_ cwd: String, in repos: [RepoEntry]) -> (String, String?)? {
    var match: (root: String, tree: WorktreeEntry)?
    for repo in repos where repo.kind == .git {
      let trees = repo.worktrees ?? [WorktreeEntry(path: repo.id, branch: nil, isMain: true)]
      for tree in trees where cwd == tree.path || cwd.hasPrefix(tree.path + "/") {
        if tree.path.count > (match?.tree.path.count ?? 0) {
          match = (repo.id, tree)
        }
      }
    }
    return match.map { ($0.root, $0.tree.branch) }
  }

  func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    if sessionID.hasPrefix("pi:live-") {
      throw SourceError.notSupported
    }
    guard let record = records[sessionID] else { throw SourceError.unknownSession(sessionID) }
    let deadline = ContinuousClock.now + .seconds(2)
    guard let file = PiSessionFile(record.path) else { throw SourceError.notSupported }
    if let page, page.key == sessionID, page.stamp == file.stamp, page.limit == limit {
      return page.entries
    }
    guard let data = file.read(until: deadline) else { throw SourceError.notSupported }
    let entries = try PiHistory.transcript(data, header: record.header, limit: limit, until: deadline)
    page = Page(key: sessionID, stamp: file.stamp, limit: limit, entries: entries)
    return entries
  }

  func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    throw SourceError.notSupported
  }

  func send(text _: String, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func createStartWorktree(repo _: RepoEntry, branch _: String) async throws -> String {
    throw SourceError.notSupported
  }
}

extension PiSessionSource {
  static func probe(repos: RepoCatalogSource?) -> SourceProbe {
    // Defer the filesystem checks until this probe is selected (isolated hosts omit it).
    let root = SharedValue<PiSessionDirectory?>(nil)
    let status = SharedValue<PiStatusDirectory?>(nil)
    return SourceProbe(id: "pi", name: "Pi sessions", isActive: {
      let directory = PiSessionDirectory.configured()
      root.set(directory)
      let installed = PiStatusDirectory.configured()
      status.set(installed)
      return directory?.exists == true || installed?.installed == true
    }, make: {
      PiSessionSource(
        directory: { root.value },
        status: { status.value },
        catalog: { await repos?.latest?.catalog.repos ?? [] }
      )
    })
  }
}

extension SessionSummary {
  /// An archived cwd is display metadata. It grants no filesystem, git or terminal access.
  var isStoredPiHistory: Bool {
    source == "pi"
  }
}
