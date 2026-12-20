#if canImport(SQLite3)
  import Foundation
  import SQLite3
  import Synchronization
  @testable import TamokHost
  import TamokProtocol
  import Testing

  @Suite(.timeLimit(.minutes(5)))
  struct OrcaSourceTests {
    let directory: TempDirectory

    init() throws {
      directory = try TempDirectory()
    }

    let native = "33333333-3333-4333-8333-333333333333"
    private let handle = "term_22222222-2222-4222-8222-222222222222"

    func listing(
      state: String = "done",
      host: String = "local",
      address: String? = nil,
      conversation: String = "conversation-a",
      provider: String = "claude"
    ) throws -> CommandResult {
      let captured = try Fixture.data("real/orca/worktree-ps.json")
      var envelope = try #require(JSONTest.object(captured))
      var result = try #require(envelope["result"] as? [String: Any])
      var rows = try #require(result["worktrees"] as? [[String: Any]])
      rows[0]["hostId"] = host
      rows[0]["agents"] = [[
        "agentType": provider,
        "paneKey": "tab:leaf",
        "state": state,
        "updatedAt": 1000,
        "address": address ?? handle,
        "orcaSessionId": conversation,
        "displayName": "Example agent",
      ]]
      result["worktrees"] = rows
      envelope["result"] = result
      return try CommandResult(status: 0, stdout: JSONSerialization.data(withJSONObject: envelope))
    }

    var identityDatabase: URL {
      let canonical = FileAccessPolicy.realPath(directory.url.path) ?? directory.url.path
      return URL(filePath: canonical).appending(path: "links.db")
    }

    func source(
      _ runner: FakeCommandRunner, catalog: [RepoEntry] = [], discoveryInterval: Duration = .zero,
      diagnostic: @escaping @Sendable (String) -> Void = { _ in }
    ) -> OrcaSource {
      OrcaSource(
        runner: runner,
        identities: identityDatabase,
        claude: ClaudeCodeEnricher(
          configuration: .init(baseDirectory: directory.url, claudeExecutable: nil),
          runner: runner
        ),
        codex: CodexEnricher(configuration: .init(baseDirectory: directory.url)),
        discoveryInterval: discoveryInterval, catalog: { catalog }, diagnostic: diagnostic
      )
    }

    func sql(_ query: String) throws {
      var db: OpaquePointer?
      defer { sqlite3_close(db) }
      try #require(sqlite3_open(identityDatabase.path, &db) == SQLITE_OK)
      try #require(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK)
    }

    @Test func capturedWorkspaceAndScreenContracts() async throws {
      defer { directory.cleanup() }
      let row = try listing()
      let capture = try CommandResult(status: 0, stdout: Fixture.data("real/orca/screen.json"))
      let runner = FakeCommandRunner { $0.arguments.starts(with: ["terminal", "read"]) ? capture : row }
      let source = source(runner)
      let rows = try await source.discover()
      let session = try #require(rows.first)
      #expect(rows.count == 1)
      #expect(session.cwd == nil && session.repoRoot == nil && session.branch == "main")
      #expect(session.agent == "claude" && session.state == .done)
      #expect(session.capabilities == [.readScreen])
      #expect(try await source.screen(sessionID: session.id)?.vt == "example shell")
      let reason = SourceError.readOnly("Answer in Orca.")
      await #expect(throws: reason) { try await source.send(text: "draft", sessionID: session.id) }
      await #expect(throws: reason) { try await source.send(key: .enter, sessionID: session.id) }
      await #expect(throws: reason) { try await source.answer(
        permissionID: "a",
        decision: .allow,
        sessionID: session.id
      )
      }
      #expect(runner.requests.allSatisfy { !$0.inheritsEnvironment && $0.timeout == .seconds(5)
          && $0.arguments.suffix(3) == ["--environment", "local", "--json"]
          && ["worktree", "terminal"].contains($0.arguments.first ?? "") && !$0.arguments.contains("send")
      })
    }

    @Test func changedConversationCannotReadTheReplacementScreen() async throws {
      defer { directory.cleanup() }
      let first = try listing()
      let second = try listing(conversation: "replacement")
      let count = Mutex(0)
      let runner = FakeCommandRunner { _ in count.withLock { $0 += 1; return $0 == 1 ? first : second } }
      let source = source(runner)
      let rows = try await source.discover()
      let id = try #require(rows.first?.id)
      await #expect(throws: SourceError.stalePrompt) { _ = try await source.screen(sessionID: id) }
      #expect(runner.requests.count == 2)
    }

    @Test func linkedWorktreeUsesItsRepositoryCatalogEntry() async throws {
      defer { directory.cleanup() }
      let data = try listing().stdout
      var envelope = try #require(JSONTest.object(data))
      var result = try #require(envelope["result"] as? [String: Any])
      var worktrees = try #require(result["worktrees"] as? [[String: Any]])
      worktrees[0]["isMainWorktree"] = false
      worktrees[0]["path"] = "/trees/feature"
      result["worktrees"] = worktrees
      envelope["result"] = result
      let list = try CommandResult(status: 0, stdout: JSONSerialization.data(withJSONObject: envelope))
      let repo = RepoEntry(
        id: "/src/example",
        name: "Example",
        kind: .git,
        worktrees: [.init(path: "/trees/feature", branch: "feat/example", isMain: false)]
      )
      let runner = FakeCommandRunner { $0.arguments.first == "worktree" ? list : nil }
      let rows = try await source(runner, catalog: [repo]).discover()
      #expect(rows.first?.cwd == "/trees/feature" && rows.first?.repoRoot == "/src/example")
    }

    @Test func desktopStatusPreservesFailureAndUncertainty() throws {
      defer { directory.cleanup() }
      let cases: [(String, SessionState)] = [
        ("working", .working), ("waiting", .needsYou(reason: .input)), ("blocked", .needsYou(reason: .input)),
        ("failed", .failed), ("interrupted", .idle), ("done", .done), ("unconfirmed", .unknown),
      ]
      for (status, expected) in cases {
        let data = try JSONSerialization.data(withJSONObject: [
          "paneKey": "pane", "state": "done", "updatedAt": 1, "activity": ["status": status],
        ])
        #expect(try JSONDecoder().decode(OrcaCLI.Agent.self, from: data).sessionState == expected)
      }
    }

    @Test func structuredChatReadsOnlyItsOwnHistory() async throws {
      defer { directory.cleanup() }
      let listing = try listing(address: "orca_session_id:conversation-a")
      let history = #"""
      {"ok":true,"result":{"kind":"chat","source":"chat","agent":"claude","orcaSessionId":"conversation-a",
      "entries":[{"kind":"message","role":"user","text":"Example"}]}}
      """#
      for matches in [true, false] {
        let reply = matches ? history : history.replacingOccurrences(of: "conversation-a", with: "conversation-b")
        let runner = FakeCommandRunner { $0.arguments.first == "agent" ? .ok(reply) : listing }
        let source = source(runner)
        let rows = try await source.discover()
        let row = try #require(rows.first)
        #expect(row.capabilities == [.readTranscript])
        if matches {
          let entries = try await source.transcript(sessionID: row.id, limit: 500)
          #expect(entries.map(\.text) == ["Example"] && entries.first?.role == .user)
          #expect(runner.requests.last?.arguments.contains("100") == true)
        } else {
          await #expect(throws: SourceError.stalePrompt) { _ = try await source.transcript(sessionID: row.id, limit: 1)
          }
        }
      }
    }

    @Test func schemaDriftAndTruncationFailDiscovery() async throws {
      defer { directory.cleanup() }
      let raw = try Fixture.text("real/orca/worktree-ps.json")
      for reply in [
        CommandResult.ok(raw.replacingOccurrences(of: "\"agents\"", with: "\"renamed\"")),
        CommandResult(status: 0, stdout: Data(raw.utf8), truncated: true),
      ] {
        let source = source(FakeCommandRunner { _ in reply })
        await #expect(throws: SourceError.self) { _ = try await source.discover() }
      }
      let remote = try listing(host: "ssh:example")
      #expect(try await source(FakeCommandRunner { _ in remote }).discover().isEmpty)
    }

    @Test func exactLocalLinkSuppliesTheNativeTranscript() async throws {
      defer { directory.cleanup() }
      try sql("""
      PRAGMA user_version=1;
      CREATE TABLE provider_links(execution_host TEXT, wsl_distro TEXT, agent TEXT,
                                  provider_session_id TEXT, locator TEXT, orca_session_id TEXT);
      INSERT INTO provider_links VALUES('local','','claude','\(native)','','conversation-a');
      INSERT INTO provider_links VALUES('ssh:other','','claude','other','','conversation-a');
      """)
      let link = OrcaIdentity.Link(conversation: "conversation-a", provider: "claude")
      try #require(OrcaIdentity.links(at: identityDatabase)[link] == native)
      let root = "projects/-projects-example/"
      _ = try directory.write(
        root + native + ".jsonl",
        #"{"type":"assistant","message":{"content":"Exact conversation."}}"#
      )
      let response = try listing()
      let source = source(FakeCommandRunner { _ in response })
      let rows = try await source.discover()
      let row = try #require(rows.first)
      #expect(row.agentSessionID == native && row.capabilities.contains(.readTranscript))
      #expect(try await source.transcript(sessionID: row.id, limit: 3).map(\.text) == ["Exact conversation."])
      try sql("INSERT INTO provider_links VALUES('local','','claude','different','','conversation-a')")
      let changed = try await source.discover()
      #expect(changed.first?.agentSessionID == nil)
      await #expect(throws: SourceError.notSupported) { _ = try await source.transcript(sessionID: row.id, limit: 3) }
    }
  }
#endif
