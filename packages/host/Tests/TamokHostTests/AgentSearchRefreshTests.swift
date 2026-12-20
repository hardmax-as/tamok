#if canImport(SQLite3)
  import Dispatch
  import Foundation
  @testable import TamokHost
  import TamokProtocol
  import Testing

  @Suite(.timeLimit(.minutes(5)))
  struct AgentSearchRefreshTests {
    @Test func elapsedBudgetReturnsPartialAndCancelledPassCanResume() async throws {
      let home = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: home) }
      let id = UUID()
      let dir = home.appending(path: ".claude/projects/project")
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let rows = [
        #"{"type":"user","cwd":"/project","sessionId":"\#(id)","message":{"content":"prepare release"}}"#,
        #"{"type":"assistant","message":{"content":"notes today"}}"#,
        #"{"type":"attachment","attachment":"#
          + #"{"type":"queued_command","origin":{"kind":"human"},"prompt":"lighthouse"}}"#,
        #"{"type":"attachment","attachment":{"type":"queued_command","origin":{"kind":"peer"},"prompt":"peeronly"}}"#,
      ]
      try rows.joined(separator: "\n").write(to: dir.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
      var config = HostConfig(dataDirectory: home)
      config.agentSessionSearch = true
      let index = AgentSearchIndex(config: config, home: home, budget: .zero)
      let first = try await index.search("lighthouse", scope: .all)
      #expect(first.stillIndexing == true && first.results.isEmpty)
      let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await index.finishRefresh()
      }
      await #expect(throws: CancellationError.self) { try await cancelled.value }
      #expect(await index.parsedFiles == 0)
      try await index.finishRefresh()
      #expect(try await index.search("lighthouse", scope: .all).results.map(\.sessionId) == [id])
      #expect(try await index.search("release notes", scope: .all).results.isEmpty)
      #expect(try await index.search("peeronly", scope: .all).results.isEmpty)
      _ = try await index.delete()
      try await index.finishRefresh()
      #expect(!FileManager.default.fileExists(atPath: first.indexLocation))
    }

    @Test func partialPageOmitsDeletedAndChangedTranscripts() async throws {
      let home = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: home) }
      let archive = home.appending(path: ".claude/projects/example")
      try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
      let live = UUID(), deleted = UUID(), changed = UUID()
      func file(_ id: UUID) -> URL {
        archive.appending(path: "\(id).jsonl")
      }
      for id in [live, deleted, changed] {
        let row = #"{"type":"user","cwd":"/project","sessionId":"\#(id)","message":{"content":"lighthouse"}}"#
        try Data(row.utf8).write(to: file(id))
      }

      var config = HostConfig(dataDirectory: home)
      config.agentSessionSearch = true
      let index = AgentSearchIndex(config: config, home: home, budget: .zero)
      _ = try await index.search("lighthouse", scope: .all)
      try await index.finishRefresh()
      let before = try await index.search("lighthouse", scope: .all)
      #expect(Set(before.results.map(\.sessionId)) == [live, deleted, changed])

      try FileManager.default.removeItem(at: file(deleted))
      try Data().write(to: file(changed))
      let partial = try await index.search("lighthouse", scope: .all)
      #expect(partial.stillIndexing == true)
      #expect(partial.results.map(\.sessionId) == [live])
    }

    @Test func archiveReadRejectsReplacedAncestor() throws {
      let home = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: home) }
      let local = home.appending(path: ".claude/projects/example")
      let other = home.appending(path: "other")
      let manager = FileManager.default
      try manager.createDirectory(at: local, withIntermediateDirectories: true)
      let file = local.appending(path: "transcript.jsonl")
      try Data("original".utf8).write(to: file)
      #expect(BoundedFile.open(beneath: home, file: file) { $0.whole(maxBytes: 16) } == Data("original".utf8))
      try manager.moveItem(at: local, to: other)
      try manager.createSymbolicLink(at: local, withDestinationURL: other)
      #expect(BoundedFile.open(beneath: home, file: file) { $0.whole(maxBytes: 16) } == nil)
    }

    @Test func stopBypassesOccupiedSearchIndexOnSameConnection() async throws {
      let host = try await TestHost.start()
      defer { Task { await host.stop() } }
      let device = try await host.pairDevice()
      let client = host.connect(token: device.token)
      defer { client.close() }
      var hello = Hello(deviceId: device.deviceId, lastSeq: nil)
      hello.agentSearchVersion = 1
      try await client.send(.hello(hello))
      _ = try await client.receive()
      let release = DispatchSemaphore(value: 0)
      defer { release.signal() }
      await withCheckedContinuation { started in
        Task { await host.runtime.server.agentSearch.hold(release, started: started) }
      }
      try await client.send(.searchAgentSessions(requestId: "scan", query: "query", scope: .all))
      try await client.send(.sendKey(requestId: "stop", sessionId: "fixture:docs", key: .ctrlC))
      let frame: ServerFrame = try await client.receive {
        switch $0 {
        case .agentSearch("scan", _), .writeResult("stop", _): $0
        default: nil
        }
      }
      #expect(frame == .writeResult(requestId: "stop", error: nil))
    }
  }

  private extension AgentSearchIndex {
    func hold(_ release: DispatchSemaphore, started: CheckedContinuation<Void, Never>) {
      started.resume()
      _ = release.wait(timeout: .now() + .seconds(15))
    }
  }
#endif
