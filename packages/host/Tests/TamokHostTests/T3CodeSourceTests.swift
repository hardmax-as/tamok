import Foundation
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(SQLite3)
  import SQLite3
#endif

@Suite(.timeLimit(.minutes(5)))
struct T3CodeParserTests {
  @Test func parsesScrubbedFixtureThreadsAndMessages() throws {
    let snapshot = try T3CodeParsers.parseSnapshotJSON(Fixture.data("t3code/state.json"))
    #expect(snapshot.threads.map(\.id) == ["thr_refactor01", "thr_settled02"])
    #expect(snapshot.threads[0].title == "Harden SQLite snapshot reader")
    #expect(snapshot.threads[0].worktreePath == "/Users/example/src/demo-app/.t3-worktrees/sqlite-snapshot")
    #expect(snapshot.threads[0].projectPath == "/Users/example/src/demo-app")
    #expect(snapshot.threads[0].provider == "claude")
    #expect(snapshot.threads[0].branch == "feat/sqlite-snapshot")
    #expect(T3CodeParsers.mapState(snapshot.threads[0]) == .needsYou(reason: .permission))
    #expect(T3CodeParsers.mapState(snapshot.threads[1]) == .idle)

    let messages = try #require(snapshot.messagesByThread["thr_refactor01"])
    // Chronological order after reversing DESC query rows.
    #expect(messages.map(\.id) == ["msg_01", "msg_02"])
    let entries = T3CodeParsers.transcriptEntries(from: messages, limit: 10)
    #expect(entries.map(\.role) == [.user, .assistant])
  }

  @Test func failsLoudlyWhenRequiredThreadFieldDisappearsOrJSONIsMalformed() {
    #expect(throws: T3CodeSchemaError.malformedJSON) {
      _ = try T3CodeParsers.parseSnapshotJSON(Data("corrupt".utf8))
    }
    #expect(throws: T3CodeSchemaError.malformedJSON) {
      _ = try T3CodeParsers.parseSnapshotJSON(Data(repeating: 0x20, count: T3CodeParsers.maxSnapshotJSONBytes + 1))
    }
    #expect(throws: T3CodeSchemaError.missingRequiredField("thread_id")) {
      _ = try T3CodeParsers.parseThreadRows([["title": "orphan", "updated_at": "2026-12-09T18:30:00Z"]])
    }
    #expect(throws: T3CodeSchemaError.missingRequiredField("updated_at")) {
      _ = try T3CodeParsers.parseThreadRows([["thread_id": "thr_1", "title": "no-date"]])
    }
    #expect(throws: T3CodeSchemaError.invalidIdentifier("-bad")) {
      _ = try T3CodeParsers.parseThreadRows([["thread_id": "-bad", "updated_at": "2026-12-09T18:30:00Z"]])
    }
    #expect(throws: T3CodeSchemaError.missingRequiredField("role")) {
      _ = try T3CodeParsers.parseMessageRows([["message_id": "m1", "thread_id": "thr_1", "text": "hi"]])
    }
  }

  @Test func mapsAllT3CodeThreadStates() {
    let base = T3CodeThread(id: "t1", title: "Demo", updatedAt: Date(timeIntervalSince1970: 1_764_331_200))
    var t = base
    t.status = "running"
    #expect(T3CodeParsers.mapState(t) == .working)
    t.status = "waiting_input"
    #expect(T3CodeParsers.mapState(t) == .needsYou(reason: .question))
    t.status = "failed"
    #expect(T3CodeParsers.mapState(t) == .failed)
    t.status = "running"
    t.settledOverride = true
    #expect(T3CodeParsers.mapState(t) == .idle)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct T3CodeSourceTests {
  @Test func returnsEmptySilentlyWhenDataDirectoryIsAbsent() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let missing = URL(fileURLWithPath: "/nonexistent-tamok-t3-\(UUID().uuidString)")
    let source = T3CodeSource(configuration: .init(dataDirectory: missing), runner: runner)
    #expect(try await source.discover().isEmpty)
    #expect(runner.requests.isEmpty)
  }

  @Test func probeResolvesDirectoryDynamicallyWithoutSubprocesses() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let dataDir = temp.url.appending(path: "late-t3")
    let runner = FakeCommandRunner { _ in .ok("") }
    let context = TerminalProbeContext(
      runner: runner,
      claude: ClaudeCodeEnricher(runner: runner),
      codex: CodexEnricher(),
      worktrees: WorktreeResolver(runner: runner),
      claimed: SharedValue([])
    )
    let missing = SourceRegistration.t3codeProbe(context, dataDirectory: { nil })
    #expect(missing.id == "t3code")
    #expect(missing.isInstalled?() == false)
    #expect(await missing.check() == .inactive)

    let dynamic = SourceRegistration.t3codeProbe(context, dataDirectory: {
      FileManager.default.fileExists(atPath: dataDir.path) ? dataDir : nil
    })
    #expect(dynamic.isInstalled?() == false)
    #expect(await dynamic.check() == .inactive)
    try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    try Data().write(to: dataDir.appending(path: "statev2.sqlite"))
    #expect(dynamic.isInstalled?() == true)
    #expect(await dynamic.check() == .active)
    #expect(runner.requests.isEmpty)
  }

  @Test func rejectsIntermediateSymlinkComponentInSnapshotPath() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let realSub = temp.url.appending(path: "real-userdata")
    try FileManager.default.createDirectory(at: realSub, withIntermediateDirectories: true)
    try Data("stub".utf8).write(to: realSub.appending(path: "statev2.sqlite"))
    let linkSub = temp.url.appending(path: "userdata")
    try FileManager.default.createSymbolicLink(at: linkSub, withDestinationURL: realSub)

    await #expect(throws: ReadOnlySQLiteError.rejected("rejected intermediate component")) {
      _ = try await ReadOnlySQLite.withSnapshot(
        beneath: temp.url, relativeComponents: ["userdata", "statev2.sqlite"]
      ) { _, _ in 0 }
    }
  }

  @Test func refusesEveryWriteExplicitlyAsReadOnly() async throws {
    let world = try T3CodeConformance.world(running: true)
    defer { world.cleanup() }
    _ = try await world.source.discover()
    #expect(world.source.writeRefusal == T3CodeSource.writeRefusal)
    await #expect(throws: SourceError.readOnly(T3CodeSource.writeRefusal)) {
      try await world.source.send(text: "hello", sessionID: "t3code:thr_refactor01")
    }
    await #expect(throws: SourceError.readOnly(T3CodeSource.writeRefusal)) {
      try await world.source.paste(text: "hello", sessionID: "t3code:thr_refactor01")
    }
    await #expect(throws: SourceError.readOnly(T3CodeSource.writeRefusal)) {
      try await world.source.send(key: .enter, sessionID: "t3code:thr_refactor01")
    }
  }

  #if canImport(SQLite3)
    @Test func readsRealV2AndV1SQLiteDatabasesSafely() async throws {
      let temp = try TempDirectory()
      defer { temp.cleanup() }
      let v2Dir = temp.url.appending(path: "v2")
      try FileManager.default.createDirectory(at: v2Dir, withIntermediateDirectories: true)
      let v2Path = v2Dir.appending(path: "statev2.sqlite").path
      try Self.createT3Database(at: v2Path, tableName: "orchestration_v2_projection_threads")

      let runner = FakeCommandRunner { _ in nil }
      let v2Source = T3CodeSource(
        configuration: .init(dataDirectory: v2Dir),
        runner: runner,
        worktrees: WorktreeResolver(runner: runner)
      )
      let v2Sessions = try await v2Source.discover()
      #expect(v2Sessions.map(\.id) == ["t3code:thr_01"])
      #expect(v2Sessions[0].title == "SQLite V2 thread")
      #expect(v2Sessions[0].agent == "claude")
      #expect(v2Sessions[0].state == .needsYou(reason: .permission))
      #expect(v2Sessions[0].capabilities == [.readTranscript])
      let entries = try await v2Source.transcript(sessionID: "t3code:thr_01", limit: 5)
      #expect(entries.count == 2)
      #expect(entries[0].role == .user && entries[1].role == .assistant)
      #expect(!FileManager.default.fileExists(atPath: v2Path + "-shm"))

      // Legacy V1 (`state.sqlite`) also works cleanly when `statev2.sqlite` is absent.
      let v1Dir = temp.url.appending(path: "v1")
      try FileManager.default.createDirectory(at: v1Dir, withIntermediateDirectories: true)
      try Self.createT3Database(at: v1Dir.appending(path: "state.sqlite").path, tableName: "projection_threads")
      let v1Source = T3CodeSource(
        configuration: .init(dataDirectory: v1Dir),
        runner: runner,
        worktrees: WorktreeResolver(runner: runner)
      )
      let v1Sessions = try await v1Source.discover()
      #expect(v1Sessions.map(\.id) == ["t3code:thr_01"])
    }

    private static func createT3Database(at path: String, tableName: String) throws {
      var db: OpaquePointer?
      defer { sqlite3_close(db) }
      try #require(sqlite3_open(path, &db) == SQLITE_OK)
      let payload = #"{"provider":"claude","status":"waiting_approval","preview":"Approve build?"}"#
      let sql = """
      CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT NOT NULL);
      CREATE TABLE \(tableName) (
        thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, branch TEXT,
        worktree_path TEXT, latest_turn_id TEXT, updated_at TEXT NOT NULL, payload_json TEXT
      );
      CREATE TABLE projection_thread_messages (
        message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, role TEXT NOT NULL,
        text TEXT NOT NULL, created_at TEXT NOT NULL
      );
      INSERT INTO projection_projects VALUES ('p1', '/Users/example/src/demo-app');
      INSERT INTO \(tableName) VALUES (
        'thr_01', 'p1', 'SQLite V2 thread', 'feat/v2',
        '/Users/example/src/demo-app/.t3/wt', 'turn_1', '2026-12-09T18:30:00Z', '\(payload)'
      );
      INSERT INTO projection_thread_messages VALUES (
        'm1', 'thr_01', 'user', 'Run tests', '2026-12-09T18:28:00Z'
      );
      INSERT INTO projection_thread_messages VALUES (
        'm2', 'thr_01', 'assistant', 'Approve build?', '2026-12-09T18:29:00Z'
      );
      """
      try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
  #endif
}
