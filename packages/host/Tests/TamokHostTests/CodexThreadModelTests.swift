#if canImport(SQLite3)
  import Foundation
  import SQLite3
  @testable import TamokHost
  import TamokProtocol
  import Testing

  @Suite(.timeLimit(.minutes(5)))
  struct CodexThreadModelTests {
    @Test func longTurnReadsOnlyItsOwnIndexedSettingsOnColdStart() async throws {
      let temp = try TempDirectory()
      defer { temp.cleanup() }
      let name = "rollout-019d0000-0000-7000-8000-000000000002.jsonl"
      let context = try Fixture.text("real/codex/model-effort.jsonl")
      let filler = String(repeating: "{}\n", count: 100)
      let file = try temp.write(name, context + "\n" + filler)
      var db: OpaquePointer?
      #expect(sqlite3_open(temp.url.appending(path: "state_5.sqlite").path, &db) == SQLITE_OK)
      defer { sqlite3_close(db) }
      let schema = "CREATE TABLE threads(id TEXT PRIMARY KEY, rollout_path TEXT, model TEXT, reasoning_effort TEXT)"
      try #require(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
      let id = try #require(CodexParsers.threadID(fromRolloutName: name))
      let insert = "INSERT INTO threads VALUES (?, ?, 'gpt-6.2-astra', 'high')"
      var statement: OpaquePointer?
      try #require(sqlite3_prepare_v2(db, insert, -1, &statement, nil) == SQLITE_OK)
      let inserted = id.withCString { thread in
        file.path.withCString { path in
          defer { sqlite3_finalize(statement) }
          sqlite3_bind_text(statement, 1, thread, -1, nil)
          sqlite3_bind_text(statement, 2, path, -1, nil)
          return sqlite3_step(statement)
        }
      }
      try #require(inserted == SQLITE_DONE)
      let enricher = CodexEnricher(configuration: .init(baseDirectory: temp.url, statusTailBytes: 200))
      let initial = await enricher.tailSummary(path: file.path)
      #expect(initial.model == SessionModel(name: "gpt-6.2-astra", effort: "high"))
      #expect(CodexThreadModel.read(base: temp.url, rollout: "/other/" + name) == nil)
      try Data((filler + context + "\n").utf8).write(to: file)
      let recent = await enricher.tailSummary(path: file.path)
      #expect(recent.model?.observedAt != nil)
      let handle = try FileHandle(forWritingTo: file)
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: Data(String(repeating: "{}\n", count: 50).utf8))
      let appended = await enricher.tailSummary(path: file.path)
      #expect(appended.model == recent.model)
    }
  }
#endif
