#if canImport(SQLite3)
  import Foundation
  @testable import TamokHost
  import TamokProtocol
  import Testing

  @Suite(.timeLimit(.minutes(5)))
  struct AgentSearchTests {
    private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/real")
    private let claudeFile = ".claude/projects/example/de3acd34-ae7c-4abb-8f8d-c1e3b09e4e1c.jsonl"
    private let codexFile = ".codex/sessions/2026/12/rollout-2026-12-01-1fb93c88-8060-449d-82b0-ffdeb1ea1072.jsonl"
    private let manager = FileManager.default

    private func install(_ source: String, at path: String, home: URL) throws -> URL {
      let file = home.appending(path: path)
      try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try manager.copyItem(at: fixtures.appending(path: source), to: file)
      return file
    }

    @Test func optInPersistsCursorsAndDeleteAlsoWorksWhileDisabled() async throws {
      let home = try makeTempDirectory()
      defer { try? manager.removeItem(at: home) }
      let file = try install("claude/transcript.jsonl", at: claudeFile, home: home)
      let environment = ["TAMOK_DATA_DIR": home.path]
      let off = try AgentSearchIndex(config: HostConfig.load(environment: environment), home: home)
      let disabled = try await off.search("content", scope: .all)
      #expect(!disabled.enabled && disabled.results.isEmpty)
      #expect(!manager.fileExists(atPath: disabled.indexLocation))
      #expect(await off.parsedFiles == 0)

      try Data(#"{"agentSessionSearch":true}"#.utf8).write(to: home.appending(path: "config.json"))
      let config = try HostConfig.load(environment: environment)
      let on = AgentSearchIndex(config: config, home: home, budget: .seconds(20))
      let hit = try #require(try await on.search("content placeholder 2", scope: .all).results.first)
      #expect(hit.agent == .claude && hit.folder == "/Users/example/project-5")
      #expect(hit.resumeCommand == ["claude", "--resume", "de3acd34-ae7c-4abb-8f8d-c1e3b09e4e1c"])
      #expect(try await on.search("command placeholder", scope: .all).results.isEmpty)
      #expect(try await on.search("content placeholder 78", scope: .all).results.isEmpty)
      #expect(try await on.canResume(hit.sessionId, agent: .claude, folder: hit.folder))
      #expect(try await !on.canResume(hit.sessionId, agent: .codex, folder: hit.folder))
      #expect(try await !on.canResume(hit.sessionId, agent: .claude, folder: "/somewhere-else"))
      #expect(try await !off.canResume(hit.sessionId, agent: .claude, folder: hit.folder))
      #expect(await on.parsedFiles == 1)

      let restarted = AgentSearchIndex(config: config, home: home, budget: .seconds(20))
      #expect(try await restarted.search("content", scope: .all).results.count == 1)
      #expect(await restarted.parsedFiles == 0)
      let tail = try FileHandle(forWritingTo: file)
      try tail.seekToEnd()
      let line = #"{"type":"assistant","message":{"content":"Lighthouse"},"timestamp":"2026-12-01T10:00:00Z"}"#
      try tail.write(contentsOf: Data(("\n" + line + "\n").utf8))
      try tail.close()
      let changed = try #require(try await restarted.search("lighthouse", scope: .all).results.first)
      #expect(changed.messageCount == hit.messageCount + 1)
      #expect(changed.lastActivity > hit.lastActivity)
      #expect(await restarted.parsedFiles == 1)
      try manager.removeItem(at: file)
      #expect(try await !on.canResume(hit.sessionId, agent: .claude, folder: hit.folder))
      #expect(try await restarted.search("lighthouse", scope: .all).results.isEmpty)
      _ = try await off.delete()
      _ = try await off.delete()
      _ = try await on.search("", scope: .all)
      #expect(!manager.fileExists(atPath: disabled.indexLocation))
    }

    @Test func anIndexedHitOutsideRecentsResumesOnlyFromItsOriginalArchive() async throws {
      let home = try makeTempDirectory()
      defer { try? manager.removeItem(at: home) }
      _ = try install("claude/transcript.jsonl", at: claudeFile, home: home)
      var config = HostConfig(dataDirectory: home)
      config.agentSessionSearch = true
      let index = AgentSearchIndex(config: config, home: home, budget: .seconds(20))
      let hit = try #require(try await index.search("content", scope: .all).results.first)
      let world = try await StartWorld.make(catalogPath: hit.folder) {
        try await index.canResume($0, agent: $1, folder: $2)
      }
      defer { world.cleanup() }
      let result = await world.service.start(
        world.request, requestId: "archive", deviceId: world.device, conversationId: hit.sessionId.uuidString
      )
      #expect(result.error == nil)
      let session = try #require(try await world.source.discover().first)
      #expect(session.cwd == hit.folder && UUID(uuidString: session.agentSessionID ?? "") == hit.sessionId)

      let archive = home.appending(path: ".claude")
      let recent = RecentConversations(claude: archive, codex: home.appending(path: ".codex"))
      #expect(await recent.list(path: hit.folder).contains { UUID(uuidString: $0.id) == hit.sessionId })
      let moved = home.appending(path: "moved-archive")
      try manager.moveItem(at: archive, to: moved)
      try manager.createSymbolicLink(at: archive, withDestinationURL: moved)
      #expect(try await !index.canResume(hit.sessionId, agent: hit.agent, folder: hit.folder))
      #expect(await recent.list(path: hit.folder).isEmpty)
      #expect(try await index.search("content", scope: .all).results.isEmpty)
      #expect(try await !index.canResume(hit.sessionId, agent: hit.agent, folder: hit.folder))
    }

    @Test func scopesAndSnippetsUseOnlyConversationText() async throws {
      let home = try makeTempDirectory()
      defer { try? manager.removeItem(at: home) }
      _ = try install("claude/transcript.jsonl", at: claudeFile, home: home)
      let file = try install("codex/rollout.jsonl", at: codexFile, home: home)
      let handle = try FileHandle(forWritingTo: file)
      try handle.seekToEnd()
      let pad = String(repeating: "x", count: 2400)
      let text = pad + " lantern " + String(repeating: "ø", count: 3000) + " unreachable"
      let row = #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":"\#(text)"}}"#
      try handle.write(contentsOf: Data(("\n" + row + "\n").utf8))
      try handle.close()
      var config = HostConfig(dataDirectory: home)
      config.agentSessionSearch = true
      let index = AgentSearchIndex(config: config, home: home, budget: .seconds(20))
      let tree = "/Users/example/project-2"
      let project = "/Users/example/project-5"
      let repos = [RepoEntry(
        id: project,
        name: "Example",
        kind: .git,
        worktrees: [WorktreeEntry(path: tree, branch: "topic", isMain: false)]
      )]
      func results(_ query: String, _ scope: AgentSearchScope) async throws -> [AgentSearchHit] {
        try await index.search(query, scope: scope, repos: repos).results
      }
      #expect(try await results("placeholder", .all).count == 2)
      #expect(try await results("placeholder", .project(project)).count == 2)
      #expect(try await results("placeholder", .worktree(tree)).map(\.agent) == [.codex])
      #expect(try await results("placeholder", .project(tree)).isEmpty)
      #expect(try await results("placeholder 163", .worktree(tree)).isEmpty)
      #expect(try await results("placeholder 85", .worktree(tree)).isEmpty)
      #expect(try await results("unreachable", .all).isEmpty)
      let hit = try #require(try await results("lantern", .worktree(tree)).first)
      #expect(hit.sampled)
      #expect(hit.snippet.contains("lantern") && hit.snippet.utf8.count <= 240)
      #expect(hit.resumeCommand == ["codex", "resume", "1fb93c88-8060-449d-82b0-ffdeb1ea1072"])
      #expect(hit.project == project && hit.worktree == tree && hit.messageCount > 0)
      #expect(try await results("\" OR *", .all).isEmpty)
    }

    @Test func oversizedTranscriptSkipsTheMiddleAndKeepsRecentMessages() async throws {
      let home = try makeTempDirectory()
      defer { try? manager.removeItem(at: home) }
      let file = try install("claude/transcript.jsonl", at: claudeFile, home: home)
      let fd = try FileHandle(forWritingTo: file)
      try fd.seekToEnd()
      let giant = Data(repeating: 0x78, count: SearchTranscript.sampleBytes + 1)
      try fd.write(contentsOf: giant)
      try fd.write(contentsOf: Data(#"\#n{"type":"user","message":{"content":"omittedmiddle"}}\#n"#.utf8))
      try fd.write(contentsOf: giant)
      try fd.write(contentsOf: Data(#"\#n{"type":"assistant","message":{"content":"recentmessage"}}\#n"#.utf8))
      try fd.close()
      var config = HostConfig(dataDirectory: home)
      config.agentSessionSearch = true
      let index = AgentSearchIndex(config: config, home: home, budget: .seconds(20))
      let hit = try #require(try await index.search("recentmessage", scope: .all).results.first)
      #expect(hit.sampled)
      #expect(try await index.search("omittedmiddle", scope: .all).results.isEmpty)
      #expect(await SecureFile.permissions(of: index.location) == 0o600)
    }

    @Test func pairedSearchRequiresVersionOne() async throws {
      let host = try await TestHost.start()
      defer { Task { await host.stop() } }
      let device = try await host.pairDevice()
      for version: Int? in [nil, 2, 1] {
        let socket = host.connect(token: device.token)
        defer { socket.close() }
        var hello = Hello(deviceId: device.deviceId, lastSeq: nil)
        hello.agentSearchVersion = version
        try await socket.send(.hello(hello))
        try await socket.send(.searchAgentSessions(requestId: "test", query: "lantern", scope: .all))
        let frame: ServerFrame = try await socket.receive {
          switch $0 {
          case .writeResult("test", _), .agentSearch("test", _): $0
          default: nil
          }
        }
        if version == 1 {
          guard case let .agentSearch(_, page) = frame else { Issue.record("Missing page"); return }
          #expect(!page.enabled && page.results.isEmpty && !page.indexLocation.isEmpty)
        } else {
          guard case let .writeResult(_, error) = frame else { Issue.record("Missing refusal"); return }
          #expect(error?.code == .unsupportedVersion)
        }
      }
    }

    @Test func indexingRequiresAnExplicitSettingAndRestart() async throws {
      let host = try await TestHost.start()
      defer { Task { await host.stop() } }
      let (client, _) = try await settingsClient(host)
      defer { client.close() }
      let key = HostSettingKey.agentSessionSearch
      #expect(try await settingsRequest(client, .readSettings(requestId: "initial")).agentSessionSearch == false)
      let saved = try await settingsRequest(client, .updateSettings(requestId: "search", changes: [
        SettingChange(key: key, value: .bool(true)),
      ]))
      #expect(saved.agentSessionSearch == true && saved.restartPending.contains(key))
      let running = await host.runtime.server.agentSearch.enabled
      #expect(!running)
    }
  }
#endif
