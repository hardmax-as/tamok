#if canImport(SQLite3)
  import Foundation
  @testable import TamokHost
  import TamokProtocol
  import Testing

  extension OrcaSourceTests {
    @Test(arguments: [false, true])
    func imageChunksRequireTheLiveProviderLink(_ joined: Bool) async throws {
      defer { directory.cleanup() }
      try seedIdentity("claude")
      let capture = try Fixture.data("real/claude/tool-image.jsonl")
      _ = try directory.write("projects/sample/" + native + ".jsonl", capture)
      let reply = try listing()
      let orca = source(FakeCommandRunner { _ in reply }, discoveryInterval: .seconds(3600))
      let host = try await TestHost.start()
      defer { Task { await host.stop() } }
      let registry = host.runtime.registry
      await registry.add(orca)
      if joined {
        await registry.add(OrcaImageProvider(native: native, capture: capture))
      }
      let row = try #require(await registry.sessions.first { $0.source == "orca" })
      let entries = try await registry.transcript(sessionID: row.id, limit: 10)
      let image = try #require(entries.first?.toolResult?.imageIDs.first)
      let lease = try #require(registry.transcriptImages.lease(for: row.id))
      #expect(lease.owner.historySource == (joined ? "claude" : "orca"))
      let device = try await host.pairDevice()
      let phone = host.connect(token: device.token)
      defer { phone.close() }
      try await phone.hello(deviceId: device.deviceId)
      try await phone.send(.readFile(requestId: "valid", sessionId: row.id, request: .init(path: image)))
      let valid = try await phone.receive { $0.contains { $0.writeResult("valid") != nil } }
      let chunk = try #require(valid.compactMap(\.fileContent).first)
      #expect(chunk.path == image && !chunk.data.isEmpty)

      try sql("UPDATE provider_links SET provider_session_id='replacement'")
      try await phone.send(.readFile(requestId: "revoked", sessionId: row.id, request: .init(path: image, offset: 1)))
      let refused = try await phone.receive { $0.contains { $0.writeResult("revoked") != nil } }
      #expect(refused.compactMap(\.fileContent).isEmpty)
      let outcomes = refused.compactMap { $0.writeResult("revoked") }
      #expect(outcomes.map { $0?.previewRefusal } == [.notFound])
      #expect(registry.transcriptImages.byteCount(image, sessionID: row.id) == nil)
    }

    @Test func rediscoveryDropsImagesAndAnOldWriterCannotRestoreThem() async throws {
      defer { directory.cleanup() }
      try seedIdentity("claude")
      let capture = try Fixture.data("real/claude/tool-image.jsonl")
      let reply = try listing()
      let registry = SessionRegistry()
      await registry.register(source(FakeCommandRunner { _ in reply }))
      await registry.register(OrcaImageProvider(native: native, capture: capture))
      await registry.refreshAll()
      let row = try #require(await registry.sessions.first { $0.source == "orca" })
      let entries = try await registry.transcript(sessionID: row.id, limit: 10)
      let image = try #require(entries.first?.toolResult?.imageIDs.first)
      let cache = registry.transcriptImages
      let lease = try #require(cache.lease(for: row.id))
      let oldWriter = cache.writer(for: row.id, lease: lease)
      try sql("DELETE FROM provider_links")
      await registry.refreshAll()
      _ = TranscriptImages.$store.withValue(oldWriter) { ClaudeParsers.transcript(capture, limit: 10) }
      #expect(cache.byteCount(image, sessionID: row.id) == nil)
      await #expect(throws: WireError.self) {
        _ = try await registry.transcriptImage(.init(path: image), sessionID: row.id)
      }
    }
  }

  private struct OrcaImageProvider: SessionSource {
    let id = "claude"
    let native: String
    let capture: Data

    func discover() -> [SessionSummary] {
      [.init(
        id: native,
        title: "Saved history",
        agent: id,
        agentSessionID: native,
        source: id,
        cwd: nil,
        state: .idle,
        statusSource: .stateFile,
        updatedAt: .now,
        capabilities: [.readTranscript]
      )]
    }

    func transcript(sessionID _: String, limit: Int) -> [TranscriptEntry] {
      ClaudeParsers.transcript(capture, limit: limit)
    }

    func changes() -> AsyncStream<Void> {
      AsyncStream { $0.finish() }
    }

    func screen(sessionID _: String) throws -> ScreenSnapshot? {
      throw SourceError.notSupported
    }

    func send(text _: String, sessionID _: String) throws {
      throw SourceError.notSupported
    }

    func send(key _: TerminalKey, sessionID _: String) throws {
      throw SourceError.notSupported
    }

    func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) throws {
      throw SourceError.notSupported
    }
  }
#endif
