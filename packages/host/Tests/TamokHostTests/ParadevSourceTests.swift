import Foundation
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(SQLite3)
  import SQLite3
#endif

@Suite(.timeLimit(.minutes(5)))
struct ParadevParserTests {
  @Test func parsesScrubbedFixturesAndSkipsDeletingWorkspaces() throws {
    let appState = try ParadevParsers.parseAppState(Fixture.data("paradev/app-state.json"))
    #expect(appState.lastRunVersion == "1.2.2")
    #expect(appState.workspaceHints["ws_auth01"]?.agent == "claude")

    let workspaces = try ParadevParsers.parseSnapshotJSON(
      Fixture.data("paradev/workspaces.json"),
      hints: appState.workspaceHints
    )
    #expect(workspaces.map(\.id) == ["ws_auth01", "ws_docs02"])
    #expect(workspaces[0].taskTitle == "Refresh OAuth tokens safely")
    #expect(workspaces[0].worktreePath == "/Users/example/.paradev/worktrees/demo-app/auth-refresh")
    #expect(workspaces[0].mainRepoPath == "/Users/example/src/demo-app")
    #expect(workspaces[0].branch == "feat/auth-refresh")
    #expect(workspaces[0].agentKind == "claude")
    #expect(workspaces[0].agentSessionID == "11111111-1111-4111-8111-111111111111")
    #expect(workspaces[1].isUnread == true)
    #expect(workspaces[1].agentKind == "codex")
  }

  @Test func failsLoudlyWhenRequiredFieldDisappearsOrJSONIsMalformed() {
    #expect(throws: ParadevSchemaError.malformedJSON) {
      _ = try ParadevParsers.parseSnapshotJSON(Data("not json".utf8))
    }
    #expect(throws: ParadevSchemaError.malformedJSON) {
      _ = try ParadevParsers.parseSnapshotJSON(Data(repeating: 0x20, count: ParadevParsers.maxAppStateBytes + 1))
    }
    #expect(throws: ParadevSchemaError.missingRequiredField("id")) {
      _ = try ParadevParsers.parseSQLiteRows([["name": "ws", "updated_at": "1764331200000"]])
    }
    #expect(throws: ParadevSchemaError.missingRequiredField("name")) {
      _ = try ParadevParsers.parseSQLiteRows([["id": "ws_1", "updated_at": "1764331200000"]])
    }
    #expect(throws: ParadevSchemaError.missingRequiredField("updated_at")) {
      _ = try ParadevParsers.parseSQLiteRows([["id": "ws_1", "name": "demo"]])
    }
    #expect(throws: ParadevSchemaError.invalidIdentifier("--flag")) {
      _ = try ParadevParsers.parseSQLiteRows([["id": "--flag", "name": "demo", "updated_at": "1764331200000"]])
    }
  }

  @Test func deduplicatesDuplicateWorkspaceRowsAndBuildsImmutableURI() throws {
    let rows: [[String: String?]] = [
      ["id": "ws_dup", "name": "first", "updated_at": "1764331200000", "task_title": "Newest task"],
      ["id": "ws_dup", "name": "second", "updated_at": "1764331100000", "task_title": "Older task"],
    ]
    let parsed = try ParadevParsers.parseSQLiteRows(rows)
    #expect(parsed.count == 1)
    #expect(parsed[0].taskTitle == "Newest task")
    #expect(
      ReadOnlySQLite.immutableFileURI(for: "/tmp/a%b?c#d/local.db")
        == "file:/tmp/a%25b%3Fc%23d/local.db?mode=ro&immutable=1"
    )
  }

  @Test func mapsWorkspaceStatesCorrectly() {
    let base = ParadevWorkspace(id: "ws_1", name: "demo", updatedAt: Date(timeIntervalSince1970: 1_764_331_200))
    #expect(ParadevParsers.mapState(base, hintStatus: "permission") == .needsYou(reason: .permission))
    #expect(ParadevParsers.mapState(base, hintStatus: "blocked") == .needsYou(reason: .question))
    #expect(ParadevParsers.mapState(base, hintStatus: "working") == .working)
    #expect(ParadevParsers.mapState(base, hintStatus: "failed") == .failed)
    var unread = base
    unread.isUnread = true
    #expect(ParadevParsers.mapState(unread) == .done)
    #expect(ParadevParsers.mapState(base) == .idle)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct ParadevSourceTests {
  @Test func returnsEmptySilentlyWhenDirectoryIsAbsent() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let missing = URL(fileURLWithPath: "/nonexistent-tamok-paradev-\(UUID().uuidString)")
    let source = ParadevSource(configuration: .init(homeDirectory: missing), runner: runner)
    #expect(try await source.discover().isEmpty)
    #expect(runner.requests.isEmpty)
  }

  @Test func probeResolvesDirectoryDynamicallyWithoutSubprocesses() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let home = temp.url.appending(path: "late-paradev")
    let runner = FakeCommandRunner { _ in .ok("") }
    let context = TerminalProbeContext(
      runner: runner,
      claude: ClaudeCodeEnricher(runner: runner),
      codex: CodexEnricher(),
      worktrees: WorktreeResolver(runner: runner),
      claimed: SharedValue([])
    )
    let missing = SourceRegistration.paradevProbe(context, homeDirectory: { nil })
    #expect(missing.id == "paradev")
    #expect(missing.isInstalled?() == false)
    #expect(await missing.check() == .inactive)

    let dynamic = SourceRegistration.paradevProbe(context, homeDirectory: {
      FileManager.default.fileExists(atPath: home.path) ? home : nil
    })
    #expect(dynamic.isInstalled?() == false)
    #expect(await dynamic.check() == .inactive)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try Data().write(to: home.appending(path: "local.db"))
    #expect(dynamic.isInstalled?() == true)
    #expect(await dynamic.check() == .active)
    #expect(runner.requests.isEmpty)
  }

  @Test func rejectsSymlinkAndOversizedDatabasesSafely() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let target = try temp.write("real.db", Data("not-a-db".utf8))
    let linkDir = temp.url.appending(path: "paradev-home")
    try FileManager.default.createDirectory(at: linkDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: linkDir.appending(path: "local.db"),
      withDestinationURL: target
    )

    await #expect(throws: ReadOnlySQLiteError.rejected("rejected database file")) {
      _ = try await ReadOnlySQLite.withSnapshot(beneath: linkDir, relativeComponents: ["local.db"]) { _, _ in 0 }
    }

    // Oversized DB is rejected without reading into memory.
    let bigDir = temp.url.appending(path: "big-home")
    try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
    try Data(repeating: 0x41, count: 256).write(to: bigDir.appending(path: "local.db"))
    await #expect(throws: ReadOnlySQLiteError.rejected("exceeds max bytes")) {
      _ = try await ReadOnlySQLite.withSnapshot(
        beneath: bigDir, relativeComponents: ["local.db"], maxBytes: 128
      ) { _, _ in 0 }
    }
  }

  @Test func refusesEveryWriteExplicitlyAsReadOnly() async throws {
    let world = try ParadevConformance.world(running: true)
    defer { world.cleanup() }
    _ = try await world.source.discover()
    #expect(world.source.writeRefusal == ParadevSource.writeRefusal)
    await #expect(throws: SourceError.readOnly(ParadevSource.writeRefusal)) {
      try await world.source.send(text: "hello", sessionID: "paradev:ws_auth01")
    }
    await #expect(throws: SourceError.readOnly(ParadevSource.writeRefusal)) {
      try await world.source.paste(text: "hello", sessionID: "paradev:ws_auth01")
    }
    await #expect(throws: SourceError.readOnly(ParadevSource.writeRefusal)) {
      try await world.source.send(key: .enter, sessionID: "paradev:ws_auth01")
    }
  }

  @Test func deduplicatesAgainstLiveMultiplexerSessionAndEnrichesMetadata() async {
    let live = SessionSummary(
      id: "zmx:work",
      title: "claude",
      agent: "claude",
      agentSessionID: "11111111-1111-4111-8111-111111111111",
      source: "zmx",
      cwd: "/Users/example/.paradev/worktrees/demo-app/auth-refresh",
      state: .working,
      statusSource: .stateFile,
      updatedAt: Date(),
      capabilities: [.readScreen, .sendText, .sendKeys]
    )
    let paradev = SessionSummary(
      id: "paradev:ws_auth01",
      title: "Refresh OAuth tokens safely",
      agent: "claude",
      agentSessionID: "11111111-1111-4111-8111-111111111111",
      source: "paradev",
      cwd: "/Users/example/.paradev/worktrees/demo-app/auth-refresh",
      state: .working,
      statusSource: .stateFile,
      updatedAt: Date(),
      repoRoot: "/Users/example/src/demo-app",
      branch: "feat/auth-refresh",
      capabilities: []
    )
    let standalone = SessionSummary(
      id: "paradev:ws_docs02",
      title: "release-notes",
      agent: "codex",
      source: "paradev",
      cwd: "/Users/example/.paradev/worktrees/demo-app/release-notes",
      state: .done,
      statusSource: .stateFile,
      updatedAt: Date(),
      repoRoot: "/Users/example/src/demo-app",
      branch: "docs/release-notes",
      capabilities: []
    )
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    var rows = [live.id: live, paradev.id: paradev, standalone.id: standalone]
    await registry.reconcileParadev(in: &rows)

    #expect(rows["paradev:ws_auth01"] == nil)
    #expect(rows["zmx:work"]?.repoRoot == "/Users/example/src/demo-app")
    #expect(rows["zmx:work"]?.branch == "feat/auth-refresh")
    #expect(rows["paradev:ws_docs02"] != nil)
  }

  @Test func reconcilePrioritizesExactAgentSessionIDAndPreservesMergedMetadata() async {
    let cwd = "/Users/example/.paradev/worktrees/demo-app/shared"
    let shell = SessionSummary(
      id: "zmx:aaa-shell", title: "zsh", agent: "shell", source: "zmx",
      cwd: cwd, state: .idle, statusSource: .heuristic, updatedAt: Date(), capabilities: [.sendText]
    )
    let claude = SessionSummary(
      id: "zmx:zzz-claude", title: "claude", agent: "claude",
      agentSessionID: "22222222-2222-4222-8222-222222222222", source: "zmx",
      cwd: cwd, state: .working, statusSource: .stateFile, updatedAt: Date(), capabilities: [.sendText]
    )
    let p1 = SessionSummary(
      id: "paradev:ws_1", title: "ws1", agent: "claude",
      agentSessionID: "22222222-2222-4222-8222-222222222222", source: "paradev",
      cwd: cwd, state: .working, statusSource: .stateFile, updatedAt: Date(),
      repoRoot: "/Users/example/src/demo-app", branch: nil, capabilities: []
    )
    let p2 = SessionSummary(
      id: "paradev:ws_2", title: "ws2", agent: "claude",
      agentSessionID: "22222222-2222-4222-8222-222222222222", source: "paradev",
      cwd: cwd, state: .working, statusSource: .stateFile, updatedAt: Date(),
      repoRoot: nil, branch: "feat/exact-match", capabilities: []
    )
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    var rows = [shell.id: shell, claude.id: claude, p1.id: p1, p2.id: p2]
    await registry.reconcileParadev(in: &rows)

    #expect(rows["paradev:ws_1"] == nil && rows["paradev:ws_2"] == nil)
    #expect(rows["zmx:aaa-shell"]?.repoRoot == nil && rows["zmx:aaa-shell"]?.branch == nil)
    #expect(rows["zmx:zzz-claude"]?.repoRoot == "/Users/example/src/demo-app")
    #expect(rows["zmx:zzz-claude"]?.branch == "feat/exact-match")
  }

  #if canImport(SQLite3)
    @Test func readsCleanlyClosedAndActiveWALDatabasesAndDeduplicatesTasks() async throws {
      let temp = try TempDirectory()
      defer { temp.cleanup() }
      let home = temp.url.appending(path: "paradev")
      try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
      let dbPath = home.appending(path: "local.db").path
      try Self.createParadevDatabase(at: dbPath, walMode: true)
      try Fixture.data("paradev/app-state.json").write(to: home.appending(path: "app-state.json"))
      // Verify the database header carries WAL format bytes (2, 2) at offsets 18-19 with no -wal/-shm sidecars.
      let header = try Data(contentsOf: home.appending(path: "local.db")).prefix(20)
      #expect(header.count == 20 && header[18] == 2 && header[19] == 2)
      #expect(!FileManager.default.fileExists(atPath: dbPath + "-wal"))
      #expect(!FileManager.default.fileExists(atPath: dbPath + "-shm"))

      let runner = FakeCommandRunner { _ in nil }
      let source = ParadevSource(
        configuration: .init(homeDirectory: home),
        runner: runner,
        worktrees: WorktreeResolver(runner: runner)
      )
      let closedSessions = try await source.discover()
      #expect(closedSessions.map(\.id) == ["paradev:ws_auth01"])
      #expect(closedSessions[0].title == "Refresh OAuth tokens safely (v2)")
      #expect(closedSessions[0].repoRoot == "/Users/example/src/demo-app")
      #expect(closedSessions[0].branch == "feat/auth-refresh")
      #expect(closedSessions[0].agent == "claude")
      #expect(closedSessions[0].state == .working)
      #expect(closedSessions[0].capabilities.isEmpty)
      #expect(!FileManager.default.fileExists(atPath: dbPath + "-shm"))

      // Active WAL database: keep a connection open with a committed WAL frame not yet checkpointed.
      var liveDB: OpaquePointer?
      defer { sqlite3_close(liveDB) }
      try #require(sqlite3_open(dbPath, &liveDB) == SQLITE_OK)
      let insertWAL = """
      INSERT INTO workspaces VALUES (
        'ws_wal02', 'p1', 'wt1', 'worktree', 'feat/wal',
        'wal-live', 1, NULL, 1764332000000, 1764332000000
      );
      """
      try #require(sqlite3_exec(liveDB, insertWAL, nil, nil, nil) == SQLITE_OK)
      #expect(FileManager.default.fileExists(atPath: dbPath + "-wal"))
      let activeSessions = try await source.discover()
      #expect(activeSessions.map(\.id) == ["paradev:ws_wal02", "paradev:ws_auth01"])
    }

    private static func createParadevDatabase(at path: String, walMode: Bool = false) throws {
      var db: OpaquePointer?
      defer { sqlite3_close(db) }
      try #require(sqlite3_open(path, &db) == SQLITE_OK)
      if walMode {
        try #require(sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil) == SQLITE_OK)
      }
      let sql = """
      CREATE TABLE projects (id TEXT PRIMARY KEY, main_repo_path TEXT NOT NULL, name TEXT NOT NULL);
      CREATE TABLE worktrees (id TEXT PRIMARY KEY, project_id TEXT NOT NULL, path TEXT NOT NULL, branch TEXT NOT NULL);
      CREATE TABLE workspaces (
        id TEXT PRIMARY KEY, project_id TEXT NOT NULL, worktree_id TEXT, type TEXT NOT NULL,
        branch TEXT NOT NULL, name TEXT NOT NULL, is_unread INTEGER DEFAULT 0,
        deleting_at INTEGER, updated_at INTEGER NOT NULL, last_opened_at INTEGER NOT NULL
      );
      CREATE TABLE tasks (
        id TEXT PRIMARY KEY, title TEXT NOT NULL, status TEXT NOT NULL, status_type TEXT,
        branch TEXT, deleted_at TEXT, updated_at TEXT NOT NULL
      );
      INSERT INTO projects VALUES ('p1', '/Users/example/src/demo-app', 'demo-app');
      INSERT INTO worktrees VALUES (
        'wt1', 'p1', '/Users/example/.paradev/worktrees/demo-app/auth-refresh', 'feat/auth-refresh'
      );
      INSERT INTO workspaces VALUES (
        'ws_auth01', 'p1', 'wt1', 'worktree', 'feat/auth-refresh',
        'auth-refresh', 0, NULL, 1764331200000, 1764331200000
      );
      INSERT INTO workspaces VALUES (
        'ws_del', 'p1', NULL, 'worktree', 'old', 'old', 0, 1764331000000, 1764331000000, 1764331000000
      );
      INSERT INTO tasks VALUES (
        't1', 'Older task on same branch', 'Done', 'done', 'feat/auth-refresh', NULL, '2026-12-08T10:00:00Z'
      );
      INSERT INTO tasks VALUES (
        't2', 'Refresh OAuth tokens safely (v2)', 'In Progress',
        'started', 'feat/auth-refresh', NULL, '2026-12-09T12:00:00Z'
      );
      """
      try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
      if walMode {
        try #require(sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil) == SQLITE_OK)
      }
      sqlite3_close(db)
      db = nil
      if walMode {
        // Apple's system SQLite enables persistent WAL sidecars; unlink the empty 0-byte files to simulate
        // a cleanly-closed WAL database on disk with header bytes (2, 2) and no -wal/-shm sidecars.
        try? FileManager.default.removeItem(atPath: path + "-wal")
        try? FileManager.default.removeItem(atPath: path + "-shm")
      }
    }
  #endif
}
