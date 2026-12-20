import Foundation
import TamokProtocol

/// Reconciles the persistent index on demand. Only this actor creates, updates or deletes the database.
actor AgentSearchIndex {
  let location: URL
  let enabled: Bool
  let home: URL
  private(set) var parsedFiles = 0
  private var scan: SearchScan?
  private let budget: Duration

  init(
    config: HostConfig,
    isolated: Bool = false,
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    budget: Duration = .milliseconds(150)
  ) {
    enabled = config.agentSessionSearch && !isolated
    location = config.dataDirectory.appending(path: "AgentSessionSearch/index.sqlite")
    self.home = FileAccessPolicy.realPath(home.path).map { URL(filePath: $0, directoryHint: .isDirectory) } ?? home
    self.budget = budget
  }

  private var emptyPage: AgentSearchPage {
    AgentSearchPage(enabled: enabled, indexLocation: location.path, results: [])
  }

  func delete() throws -> AgentSearchPage {
    scan = nil
    let directory = open(location.deletingLastPathComponent().path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
    guard directory >= 0 else {
      if errno == ENOENT {
        return emptyPage
      }
      throw SearchDatabase.Failure.unavailable
    }
    defer { close(directory) }
    for suffix in ["", "-journal", "-wal", "-shm"] {
      if unlinkat(directory, location.lastPathComponent + suffix, 0) != 0, errno != ENOENT {
        throw SearchDatabase.Failure.unavailable
      }
    }
    return emptyPage
  }

  func search(_ query: String, scope: AgentSearchScope, repos: [RepoEntry] = []) throws -> AgentSearchPage {
    try Task.checkCancellation()
    guard enabled else { return emptyPage }
    guard query.utf8.count <= 256, !query.utf8.contains(0) else { throw SourceError.notSupported }
    let filter: String
    let paths: [String]
    switch scope {
    case .all: (filter, paths) = ("", [])
    case let .project(path): (filter, paths) = (" AND project = ?", [path])
    case let .worktree(path): (filter, paths) = (" AND worktree = ?", [path])
    }
    guard paths.allSatisfy({ $0.hasPrefix("/") && $0.utf8.count <= 1024 && !$0.utf8.contains(0) }) else {
      throw SourceError.notSupported
    }
    let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !phrase.isEmpty else { return emptyPage }
    let deadline = ContinuousClock.now + budget
    try SecureFile.ensureDirectory(location.deletingLastPathComponent())
    let db = try SearchDatabase(location)
    if scan == nil {
      scan = try SearchScan(home: home, db: db, repos: repos)
    }
    try advance(db, until: deadline)
    var page = emptyPage
    page.stillIndexing = scan == nil ? nil : true
    // Quote the entire phrase so MATCH never interprets the user's input as FTS syntax.
    let literal = "\"" + phrase.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    let sql = """
    WITH hits AS MATERIALIZED (
      SELECT files.rowid AS file, contents.rowid AS matched, MIN(rank) AS score, activity
      FROM contents JOIN files ON files.rowid=contents.rowid/2097152 WHERE contents MATCH ?
    """ + filter + """
     GROUP BY files.rowid ORDER BY score, activity DESC, file LIMIT 24
    )
    SELECT (SELECT title FROM contents WHERE rowid=hits.file*2097152),
           snippet(contents,-1,char(1),'','…',18),agent,session,folder,worktree,project,
           messages,files.activity,sampled,files.path,files.cursor
    FROM hits JOIN files ON files.rowid=hits.file JOIN contents ON contents.rowid=hits.matched
    WHERE contents MATCH ?
    ORDER BY hits.score, hits.activity DESC, hits.file
    """
    try db.rows(sql, [literal] + paths + [literal]) { row in
      guard let agent = StartAgent(rawValue: row[2]), let id = UUID(uuidString: row[3]),
            let count = Int(row[7]), let time = Double(row[8]),
            sourceIsCurrent(path: row[10], stamp: row[11], agent: agent) else { return }
      page.results.append(AgentSearchHit(
        title: row[0], snippet: Self.snippet(row[1]), agent: agent, folder: row[4], worktree: row[5],
        project: row[6], messageCount: count, sampled: row[9] == "1", lastActivity: Date(timeIntervalSince1970: time),
        sessionId: id
      ))
    }
    return page
  }

  /// Confirm the indexed file still identifies this exact conversation and folder at launch.
  func canResume(_ id: UUID, agent: StartAgent, folder: String) throws -> Bool {
    guard enabled, FileManager.default.fileExists(atPath: location.path) else { return false }
    let db = try SearchDatabase(location)
    var matches = false
    let sql = """
    SELECT path FROM files WHERE session=? AND agent=? AND folder=?
    """
    try db.rows(sql, [id.uuidString.lowercased(), agent.rawValue, folder]) { row in
      guard !matches else { return }
      let url = URL(filePath: row[0])
      matches = openTranscript(url, agent: agent) { file in
        guard let doc = SearchTranscript.read(file, agent: agent) else { return false }
        return doc.folder == folder && doc.resumableID(in: url) == id
      } ?? false
    }
    return matches
  }

  /// The database can still contain a previous pass's rows. Reopen each candidate beneath
  /// the archive home before returning its cached text, including while reconciliation is incomplete.
  private func sourceIsCurrent(path: String, stamp: String, agent: StartAgent) -> Bool {
    openTranscript(URL(filePath: path), agent: agent) { $0.stat.searchStamp == stamp } == true
  }

  private func openTranscript<T>(_ file: URL, agent: StartAgent, _ read: (BoundedFile.Opened) -> T?) -> T? {
    let archive: String
    switch agent {
    case .claude: archive = ".claude/projects"
    case .codex: archive = ".codex/sessions"
    default: return nil
    }
    guard FileAccessPolicy.isInside(file.path, home.appending(path: archive).path) else { return nil }
    return BoundedFile.open(beneath: home, file: file, read)
  }

  private static func snippet(_ marked: String) -> String {
    // FTS limits tokens, not bytes. Even a token before the match can be thousands of characters long.
    let pieces = marked.split(separator: "\u{1}", maxSplits: 1, omittingEmptySubsequences: false)
    let leading = pieces.count == 2 ? (String(bytes: pieces[0].utf8.suffix(64), encoding: .utf8) ?? "") : ""
    let rest = (pieces.last ?? "").replacingOccurrences(of: "\u{1}", with: "")
    return SearchTranscript.capped(leading + rest, bytes: 240)
  }

  /// The command task can cancel between bounded reads, directory entries and file transactions.
  /// Deleting the index invalidates the pass, including continuations queued by other connections.
  func finishRefresh() async throws {
    guard let pass = scan else { return }
    while scan === pass {
      try Task.checkCancellation()
      try advance(SearchDatabase(location), until: .now + budget)
      await Task.yield()
    }
  }

  private func advance(_ db: SearchDatabase, until deadline: ContinuousClock.Instant) throws {
    guard let scan else { return }
    repeat {
      try Task.checkCancellation()
      switch scan.next() {
      case .enumerating: break
      case let .file(file, agent):
        try update(db, file: file, agent: agent, old: scan.previous[file.path], catalog: scan)
        scan.accept(file)
      case let .obsolete(path, cursor):
        try db.transaction { try Self.remove(db, cursor) }
        scan.previous.removeValue(forKey: path)
      case .finished:
        self.scan = nil
        return
      }
    } while ContinuousClock.now < deadline
  }

  struct Cursor {
    var rowID: String
    var stamp: String
    var session: String
    var folder: String
    var tree: String
    var project: String
    var catalogTitle: String
    init(row: [String]) {
      (rowID, stamp, session, folder, tree, project, catalogTitle) = (
        row[1],
        row[2],
        row[3],
        row[4],
        row[5],
        row[6],
        row[7]
      )
    }
  }

  private static func remove(_ db: SearchDatabase, _ cursor: Cursor) throws {
    try db.execute(
      "DELETE FROM contents WHERE rowid BETWEEN ?*2097152 AND (?+1)*2097152-1",
      [cursor.rowID, cursor.rowID]
    )
    try db.execute("DELETE FROM files WHERE rowid=?", [cursor.rowID])
  }

  private func update(
    _ db: SearchDatabase,
    file: URL,
    agent: StartAgent,
    old: Cursor?,
    catalog: SearchScan
  ) throws {
    let sample = openTranscript(file, agent: agent) { opened in
      let stamp = opened.stat.searchStamp
      let unchanged = old?.stamp == stamp && old
        .map { catalog.title(for: $0.session, agent: agent) == $0.catalogTitle } == true
      return (stamp, opened.stat.modified, unchanged, unchanged ? nil : SearchTranscript.read(opened, agent: agent))
    }
    if let old, sample?.2 == true {
      let mapped = catalog.place(old.folder)
      if mapped != (old.tree, old.project) {
        try db.execute("UPDATE files SET worktree=?, project=? WHERE rowid=?", [mapped.tree, mapped.project, old.rowID])
      }
      return
    }
    try Task.checkCancellation()
    var inserted = false
    try db.transaction {
      if let old {
        try Self.remove(db, old)
      }
      if let (stamp, modified, _, doc) = sample, let doc {
        let source = IndexedFile(url: file, agent: agent, stamp: stamp, modified: modified)
        inserted = true
        try Self.insert(db, doc: doc, source: source, catalog: catalog)
      }
      try Task.checkCancellation()
    }
    if inserted {
      parsedFiles += 1
    }
  }

  fileprivate struct IndexedFile {
    var url: URL
    var agent: StartAgent
    var stamp: String
    var modified: Date
  }
}

private extension AgentSearchIndex {
  static func insert(
    _ db: SearchDatabase, doc: SearchTranscript, source: IndexedFile, catalog: SearchScan
  ) throws {
    let agent = source.agent
    let session = doc.id?.uuidString.lowercased() ?? ""
    let catalogTitle = catalog.title(for: session, agent: agent)
    let mapped = catalog.place(doc.folder)
    let args = [
      source.url.path,
      source.stamp,
      agent.rawValue,
      session,
      doc.folder,
      mapped.tree,
      mapped.project,
      String(doc.messages.count),
      String((doc.lastActivity ?? source.modified).timeIntervalSince1970),
      catalogTitle,
      doc.sampled ? "1" : "0",
    ]
    try db.execute("INSERT INTO files VALUES(?,?,?,?,?,?,?,?,?,?,?)", args)
    guard doc.resumableID(in: source.url) != nil else { return }
    let display = [catalogTitle, doc.customTitle, doc.aiTitle, doc.firstPrompt, "\(agent.rawValue) conversation"]
      .first { !$0.isEmpty }
    // A 2 MiB sample has fewer than 2^21 JSON messages. Keep title and each message in their
    // own FTS row so phrase matching and snippets cannot cross a message boundary.
    var row = Int64(0)
    try db.rows("SELECT last_insert_rowid()") { row = Int64($0[0]) ?? 0 }
    let first = row * 2_097_152
    try db.execute("INSERT INTO contents(rowid,title) VALUES(?,?)", [String(first), display ?? ""])
    for (offset, message) in doc.messages.enumerated() {
      try Task.checkCancellation()
      try db.execute("INSERT INTO contents(rowid,body) VALUES(?,?)", [String(first + Int64(offset + 1)), message])
    }
  }
}

private extension BoundedFile.Stat {
  var searchStamp: String {
    "\(size):\(modified.timeIntervalSince1970.bitPattern)"
  }
}
