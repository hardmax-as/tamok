#if canImport(SQLite3)
  import Foundation
  import SQLite3
  import Synchronization
  @testable import TamokHost
  import TamokProtocol
  import Testing

  @Suite(.timeLimit(.minutes(5)))
  struct CodexConversationSelectionTests {
    private let terminal = "zmx:supa-codex"
    private let a = AgentHome.threadID
    private let b = "019d0000-0000-7000-8000-00000000000b"

    private func index(_ home: AgentHome, files: [URL]) throws {
      var db: OpaquePointer?
      try #require(sqlite3_open(home.codexDirectory.appending(path: "state_5.sqlite").path, &db) == SQLITE_OK)
      defer { sqlite3_close(db) }
      let schema = """
      CREATE TABLE threads(id TEXT PRIMARY KEY, cwd TEXT, title TEXT, updated_at INTEGER,
                           rollout_path TEXT, archived INTEGER, agent_path TEXT)
      """
      try #require(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
      for file in files {
        var statement: OpaquePointer?
        let insert = "INSERT INTO threads VALUES (?, ?, 'Shared title', 100, ?, 0, '/root')"
        try #require(sqlite3_prepare_v2(db, insert, -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        let id = try #require(CodexParsers.threadID(fromRolloutName: file.lastPathComponent))
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, id, -1, copy)
        sqlite3_bind_text(statement, 2, AgentHome.codexCwd, -1, copy)
        sqlite3_bind_text(statement, 3, file.path, -1, copy)
        try #require(sqlite3_step(statement) == SQLITE_DONE)
      }
    }

    private func read(_ read: CodexConversationRead, over socket: WSClient) async throws -> CodexConversationPage {
      let request = UUID().uuidString
      try await socket.send(.readCodexConversation(requestId: request, read: read))
      let frames = try await socket.receive(until: { frames in frames.contains { $0.writeResult(request) != nil } })
      let pages = frames.compactMap { frame -> CodexConversationPage? in
        guard case let .codexConversation(id, page) = frame, id == request, page.read == read else { return nil }
        return page
      }
      let code = frames.compactMap { frame -> WireErrorCode? in
        guard case let .writeResult(id, error) = frame, id == request else { return nil }
        return error?.code
      }.first
      return try #require(
        pages.first,
        "Missing fixture page for \(read.thread?.uuidString ?? "list"), result \(code?.rawValue ?? "OK")"
      )
    }

    private func refused(_ frame: ClientFrame, over socket: WSClient, id: String) async throws {
      try await socket.send(frame)
      let frames = try await socket.receive(until: { frames in frames.contains { $0.writeResult(id) != nil } })
      #expect(frames.contains { frame in
        if case let .writeResult(request, error) = frame {
          return request == id && error != nil
        }
        return false
      })
      #expect(!frames.contains { frame in
        if case .codexConversation = frame {
          return true
        }
        return false
      })
    }

    private func checkHeldApproval(_ host: TestHost, row terminal: String, over socket: WSClient) async throws {
      let hook = ClaudePermissionHook(sessionID: b, cwd: AgentHome.codexCwd, toolName: "Read", toolInput: .object([:]))
      let held = Task { await host.runtime.broker.hold(hook, zmxSession: "supa-codex") }
      defer { held.cancel() }
      try await eventually { await host.runtime.registry.session("hook:" + b)?.state == .needsYou(reason: .permission) }
      let id = try #require(await host.runtime.broker.held.first?.request.id)
      #expect(await host.runtime.registry.session(terminal)?.pendingPermission == nil)
      let answer = ClientFrame.answerPermission(
        requestId: "answer",
        sessionId: terminal,
        permissionId: id,
        decision: .allow
      )
      try await refused(answer, over: socket, id: "answer")
      #expect(await host.runtime.broker.owns(permissionID: id))
    }

    private func sharedDaemon(_ home: AgentHome) throws {
      let files = try [
        CodexResumeTests().rollout(home, id: a, initial: true),
        CodexResumeTests().rollout(home, id: b, initial: false),
      ]
      try index(home, files: files)
      // The daemon may keep both threads loaded, including the thread that matched client launch.
      for id in [a, b] {
        _ = try home.temp.write("codex/thread-writer-locks/\(id).lock", "")
      }
    }

    private func chooseResumed(
      _ browse: CodexConversationRead,
      over socket: WSClient
    ) async throws -> CodexConversationRead {
      let choices = try await read(browse, over: socket)
      #expect(choices.entries.isEmpty)
      #expect(choices.choices.map(\.title) == ["Shared title", "Shared title"])
      #expect(Set(choices.choices.map { $0.id.uuidString.lowercased() }) == [a, b])
      var selected = browse
      selected.thread = try #require(UUID(uuidString: a))
      #expect(try await read(selected, over: socket).entries.last?.text == "Initial reply")
      selected.thread = try #require(UUID(uuidString: b))
      #expect(try await read(selected, over: socket).entries.last?.text == "Resumed reply")
      return selected
    }

    @Test func pairedSelectionSurvivesReconnectButCannotSendOrApprove() async throws {
      let home = try AgentHome.make()
      defer { home.cleanup() }
      try sharedDaemon(home)
      let list = Mutex(ZmxConformance.list)
      let runner = FakeCommandRunner { request in
        if request.executable == ZmxConformance.zmx {
          return .ok(request.arguments.first == "ls" ? list.withLock { $0 } : "")
        }
        if request.arguments.first == "-axo" {
          return .ok(ZmxConformance.processes)
        }
        return home.respondCommon(request)
      }
      let source = ZmxConformance.makeSource(home: home, runner: runner)
      let host = try await TestHost.start()
      defer { Task { await host.stop() } }
      await host.runtime.registry.add(source)
      let row = try #require(await host.runtime.registry.sessions.first { $0.id.hasPrefix(terminal + "~") })
      let plain = try #require(await host.runtime.registry.sessions.first { $0.id.hasPrefix("zmx:plain~") })
      let scope = try #require(row.codexConversationScope)
      let browse = CodexConversationRead(sessionId: row.id, scope: scope)
      let device = try await host.pairDevice()
      let first = host.connect(token: device.token)
      defer { first.close() }
      try await first.hello(deviceId: device.deviceId)
      let selected = try await chooseResumed(browse, over: first)
      first.close()
      let second = host.connect(token: device.token)
      defer { second.close() }
      try await second.hello(deviceId: device.deviceId)
      let resumed = try await read(selected, over: second)
      #expect(resumed.entries.map(\.role) == [.user, .tool, .tool, .assistant])
      #expect(resumed.entries.compactMap(\.toolName) == ["read", "read"])
      try await refused(.sendText(requestId: "send", sessionId: row.id, text: "fixture"), over: second, id: "send")
      try await checkHeldApproval(host, row: row.id, over: second)
      let foreign = CodexConversationRead(sessionId: plain.id, scope: scope, thread: selected.thread)
      try await refused(.readCodexConversation(requestId: "other", read: foreign), over: second, id: "other")
      list.withLock { $0 = $0.replacingOccurrences(of: "created=1795800000", with: "created=1795800001") }
      try await refused(.readCodexConversation(requestId: "stale", read: selected), over: second, id: "stale")
      _ = try await host.runtime.devices.revoke(id: device.deviceId)
      // Revocation ends live access, so the close may already have reached the client.
      try? await second.send(.readCodexConversation(requestId: "revoked", read: browse))
      await second.expectServerClose { frame in
        if case .codexConversation = frame {
          Issue.record("A revoked device received a conversation page")
        }
      }
      #expect(runner.requests(ZmxConformance.zmx, ["send"]).isEmpty)
    }

    @Test func indexAndOpenedRolloutMustStillAgree() async throws {
      let home = try AgentHome.make()
      defer { home.cleanup() }
      let file = try CodexResumeTests().rollout(home, id: b, initial: false)
      try index(home, files: [file])
      let read = try CodexConversationRead(sessionId: terminal, scope: UUID(), thread: #require(UUID(uuidString: b)))
      let codex = home.codex()
      #expect(try await codex.conversationPage(read, cwd: AgentHome.codexCwd, limit: 8).entries.last?
        .text == "Resumed reply")
      await #expect(throws: SourceError.stalePrompt) {
        try await codex.conversationPage(read, cwd: "/elsewhere", limit: 8)
      }
      let other = try CodexResumeTests().rollout(home, id: a, initial: true)
      try Data(contentsOf: other).write(to: file)
      await #expect(throws: SourceError.stalePrompt) {
        try await codex.conversationPage(read, cwd: AgentHome.codexCwd, limit: 8)
      }
      let child = JSONTest.line(["type": "session_meta", "payload": [
        "id": b, "cwd": AgentHome.codexCwd, "source": ["subagent": ["thread_spawn": ["parent_thread_id": a]]],
      ]])
      try Data((child + "\n").utf8).write(to: file)
      await #expect(throws: SourceError.stalePrompt) {
        try await codex.conversationPage(read, cwd: AgentHome.codexCwd, limit: 8)
      }
      let matching = try CodexResumeTests().rollout(home, id: b, initial: false)
      let moved = home.temp.url.appending(path: "outside.jsonl")
      try FileManager.default.moveItem(at: matching, to: moved)
      try FileManager.default.createSymbolicLink(at: file, withDestinationURL: moved)
      await #expect(throws: SourceError.stalePrompt) {
        try await codex.conversationPage(read, cwd: AgentHome.codexCwd, limit: 8)
      }
    }
  }
#endif
