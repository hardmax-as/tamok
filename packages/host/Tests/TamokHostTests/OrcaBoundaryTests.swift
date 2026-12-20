#if canImport(SQLite3)
  import Foundation
  import SQLite3
  import Synchronization
  @testable import TamokHost
  import TamokProtocol
  import Testing

  extension OrcaSourceTests {
    func seedIdentity(_ provider: String) throws {
      try sql("""
      PRAGMA journal_mode=WAL;
      PRAGMA user_version=1;
      CREATE TABLE provider_links(execution_host TEXT,wsl_distro TEXT,agent TEXT,
                                  provider_session_id TEXT,locator TEXT,orca_session_id TEXT);
      INSERT INTO provider_links VALUES('local','','\(provider)','\(native)','','conversation-a');
      """)
    }

    @Test(arguments: ["remove", "replace", "ambiguous", "ambiguousProvider"])
    func joinedRegistryTranscriptRequiresCurrentIdentity(_ change: String) async throws {
      defer { directory.cleanup() }
      try seedIdentity("opencode")
      let reply = try listing(provider: "opencode")
      let orca = source(FakeCommandRunner { _ in reply })
      let provider = FixtureSource(id: "opencode")
      let saved = SessionSummary(
        id: "history", title: "A", agent: "opencode", agentSessionID: native, source: "opencode",
        cwd: nil, state: .done, statusSource: .stateFile, updatedAt: Date(), capabilities: [.readTranscript]
      )
      await provider.add(saved, transcript: [(.assistant, "Original")])
      let registry = SessionRegistry()
      await registry.register(orca)
      await registry.register(provider)
      await registry.refreshAll()
      let id = try #require(await registry.sessions.first { $0.source == "orca" }?.id)
      #expect(try await registry.transcript(sessionID: id, limit: 1).first?.text == "Original")
      if change == "ambiguousProvider" {
        var duplicate = saved
        duplicate.id = "second"
        await provider.add(duplicate)
        await registry.refreshAll()
        await #expect(throws: SourceError.notSupported) { _ = try await registry.transcript(sessionID: id, limit: 1) }
        return
      }
      switch change {
      case "remove": try sql("DELETE FROM provider_links")
      case "replace": try sql("UPDATE provider_links SET provider_session_id='replacement'")
      default: try sql("INSERT INTO provider_links VALUES('local','','opencode','other','','conversation-a')")
      }
      await #expect(throws: SourceError.stalePrompt) { _ = try await registry.transcript(sessionID: id, limit: 1) }
    }

    @Test func identityReadsLeaveOrcaDirectoryUnchangedAndObserveCommittedWAL() async throws {
      defer { directory.cleanup() }
      try seedIdentity("claude")
      // Apple's SQLite can persist empty sidecars on close. Start with a checkpointed database alone.
      try sql("PRAGMA wal_checkpoint(TRUNCATE)")
      for suffix in ["-shm", "-wal"] {
        let sidecar = identityDatabase.path + suffix
        if FileManager.default.fileExists(atPath: sidecar) {
          try FileManager.default.removeItem(atPath: sidecar)
        }
      }
      let before = try FileManager.default.contentsOfDirectory(atPath: directory.url.path).sorted()
      #expect(before == ["links.db"])
      let reply = try listing()
      let orca = source(FakeCommandRunner { _ in reply })
      let row = try #require(try await orca.discover().first)
      #expect(row.agentSessionID == native)
      _ = try await orca.transcript(sessionID: row.id, limit: 1)
      #expect(try FileManager.default.contentsOfDirectory(atPath: directory.url.path).sorted() == before)
      var writer: OpaquePointer?
      defer { sqlite3_close(writer) }
      try #require(sqlite3_open(identityDatabase.path, &writer) == SQLITE_OK)
      try #require(sqlite3_exec(writer, "UPDATE provider_links SET provider_session_id='other'", nil, nil, nil) ==
        SQLITE_OK)
      await #expect(throws: SourceError.stalePrompt) { _ = try await orca.transcript(sessionID: row.id, limit: 1) }
      #expect(try await orca.discover().first?.agentSessionID == "other")
    }

    @Test func partialAndUnsupportedListingsPreserveRowsAsUnknownUntilRecovery() async throws {
      defer { directory.cleanup() }
      let full = try listing()
      let raw = full.stdoutString
      let empty = """
      {"ok":true,"result":{"installationId":"11111111-1111-4111-8111-111111111111",
      "worktrees":[],"truncated":false}}
      """
      let partial = CommandResult.ok(empty.replacingOccurrences(of: "false", with: "true"))
      let unsupported = CommandResult.ok(raw.replacingOccurrences(of: "\"agents\"", with: "\"private-value\""))
      let responses = SharedValue(full)
      let diagnostics = Mutex<[String]>([])
      let orca = source(FakeCommandRunner { _ in responses.value }, diagnostic: { message in
        diagnostics.withLock { $0.append(message) }
      })
      let registry = SessionRegistry()
      await registry.register(orca)
      await registry.refreshAll()
      let row = try #require(await registry.sessions.first)
      for failure in [partial, unsupported] {
        responses.set(failure)
        await registry.refreshAll()
        let retained = try #require(await registry.session(row.id))
        #expect(retained.state == .unknown && !retained.capabilities.contains(.readScreen))
      }
      #expect(diagnostics.withLock { $0 } == [
        "Orca returned a partial local session list.",
        "Orca returned an unsupported local reply.",
      ])
      responses.set(full)
      await registry.refreshAll()
      #expect(await registry.session(row.id)?.state == .done)
      responses.set(.ok(empty))
      await registry.refreshAll()
      #expect(await registry.session(row.id) == nil)
    }

    @Test(arguments: [false, true])
    func fileAndChangesHandlersRequireACataloguedGitWorktree(_ verified: Bool) async throws {
      defer { directory.cleanup() }
      let repo = try await ThrowawayRepo.make(withOrigin: false)
      defer { repo.delete() }
      let folder = try #require(FileAccessPolicy.realPath(repo.root))
      let raw = try listing().stdoutString.replacingOccurrences(of: "\\/", with: "/")
        .replacingOccurrences(of: "/projects/example", with: folder)
      let runner = FakeCommandRunner { _ in .ok(raw) }
      let catalog = [RepoEntry(
        id: folder,
        name: "Example",
        kind: verified ? .git : .folder,
        worktrees: verified ? [.init(path: folder, branch: "feat/x", isMain: true)] : nil
      )]
      let orca = source(runner, catalog: catalog)
      let host = try await TestHost.start()
      defer { Task { await host.stop() } }
      await host.runtime.registry.add(orca)
      let session = try #require(await host.runtime.registry.sessions.first { $0.source == "orca" })
      #expect(session.cwd == (verified ? folder : nil))
      let device = try await host.pairDevice()
      let client = host.connect(token: device.token)
      defer { client.close() }
      try await client.hello(deviceId: device.deviceId)
      try await client.send(.readFile(
        requestId: "file",
        sessionId: session.id,
        request: .init(path: folder + "/a.txt")
      ))
      let file = try await client.receive { $0.contains { $0.writeResult("file") != nil } }
      #expect(file.compactMap(\.fileContent).count == (verified ? 1 : 0))
      let fileResults = file.compactMap { $0.writeResult("file") }
      #expect(fileResults.map { $0?.code } == [verified ? nil : .refused])
      try await client.send(.readChanges(requestId: "changes", sessionId: session.id))
      let changes = try await client.receive { $0.contains { $0.writeResult("changes") != nil } }
      #expect(changes.compactMap(\.worktreeChanges).count == (verified ? 1 : 0))
      let changesResults = changes.compactMap { $0.writeResult("changes") }
      #expect(changesResults.map { $0?.code } == [verified ? nil : .notSupported])
    }
  }
#endif
