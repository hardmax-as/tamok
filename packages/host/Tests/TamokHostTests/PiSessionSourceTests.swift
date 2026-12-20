#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PiSessionSourceTests {
  @Test func storeBoundariesAndConfiguredDirectory() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let home = try #require(FileAccessPolicy.realPath(temp.url.path))
    let body = try Fixture.data("synthetic/pi/hello.jsonl")
    let repo = RepoEntry(id: "/repos/main", name: "main", kind: .git, worktrees: [
      WorktreeEntry(path: "/work/feature", branch: "feature", isMain: false),
    ])
    _ = try temp.write(".pi/agent/settings.json", #"{"sessionDir":"~/store"}"#)
    let file = try temp.write("store/--work-feature--/one.jsonl", body)
    _ = try temp.write("other/private.jsonl", body)
    _ = try temp.write("store/huge.jsonl", Data(count: PiSessionDirectory.maxFileBytes + 1))
    let folder = temp.url.appending(path: "store")
    let fm = FileManager.default
    try fm.createSymbolicLink(
      at: folder.appending(path: "--alias--"),
      withDestinationURL: temp.url.appending(path: "other")
    )
    try fm.createSymbolicLink(at: folder.appending(path: "alias.jsonl"), withDestinationURL: file)
    try #require(mkfifo(folder.appending(path: "pipe.jsonl").path, 0o600) == 0)
    let store = try #require(PiSessionDirectory.configured(home: home, env: [:]))
    #expect(store.path == home + "/store")
    let source = PiSessionSource(directory: { store }, catalog: { [repo] })
    let rows = try await source.discover()
    let row = try #require(rows.first)
    #expect(rows.count == 1 && row.repoRoot == repo.id && row.branch == "feature" && row.cwd == "/work/feature")
    #expect(row.agentSessionID == "fixture-session" && row.capabilities == [.readTranscript])
    #expect(try await source.transcript(sessionID: row.id, limit: 2).map(\.text) == ["Tried blue", "Green"])
    let updated = try Fixture.text("synthetic/pi/hello.jsonl").replacingOccurrences(of: "Green", with: "Amber")
    try Data(updated.utf8).write(to: file, options: .atomic)
    #expect(try await source.transcript(sessionID: row.id, limit: 2).last?.text == "Amber")
    let override = PiSessionDirectory.configured(home: home, env: ["PI_CODING_AGENT_SESSION_DIR": home + "/other"])
    #expect(override?.path == home + "/other")
    #expect(PiSessionDirectory.configured(home: home, env: ["PI_CODING_AGENT_DIR": home])?.path == home + "/sessions")
    try fm.removeItem(at: file)
    try fm.createSymbolicLink(at: file, withDestinationURL: temp.url.appending(path: "other/private.jsonl"))
    await #expect(throws: SourceError.notSupported) { try await source.transcript(sessionID: row.id, limit: 2) }
    #expect(try await source.discover().isEmpty)
  }

  @Test func onlyAnExactTerminalIdentityJoinsStoredHistory() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let history = try Fixture.text("synthetic/pi/hello.jsonl")
    _ = try temp.write("hello.jsonl", history)
    _ = try temp.write("second.jsonl", history.replacingOccurrences(of: "fixture-session", with: "other-session"))
    let source = PiSessionSource(directory: { .init(temp.url.path) })
    let registry = SessionRegistry(refreshInterval: .seconds(120))
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }
    let stored = await registry.sessions
    #expect(stored.count == 2 && stored.allSatisfy { $0.state == .unknown })
    let unknown = terminal(nativeID: nil)
    await registry.add(unknown.source)
    #expect(await registry.sessions.count == 3)
    let stale = terminal(nativeID: "fixture-session", identityAgent: "claude")
    await registry.add(stale.source)
    #expect(await registry.sessions.count == 3)
    let identified = terminal(nativeID: "fixture-session")
    await registry.add(identified.source)
    let rows = await registry.sessions
    let pane = try #require(rows.first { $0.source == "herdr" })
    #expect(rows.count == 2 && pane.capabilities.contains([.readTranscript, .readScreen]))
    #expect(try await registry.transcript(sessionID: pane.id, limit: 1).map(\.text) == ["Green"])
    // An independent copy cannot be selected by cwd or recency.
    _ = try temp.write("copy.jsonl", history)
    await registry.refresh(sourceID: "pi")
    #expect(await registry.sessions.count == 4)
    await #expect(throws: SourceError.notSupported) { try await registry.transcript(sessionID: pane.id, limit: 1) }
    await registry.remove(sourceID: "herdr")
    #expect(await registry.sessions.count == 3)
    #expect(identified.transport.methods.allSatisfy { ["pane.list", "agent.list"].contains($0) })
  }

  @Test func terminalJoinsLiveStatusBeforeHistoryExistsAndReleasesItOnShutdown() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let status = try PiStatusFixture(temp)
    let pi = PiSessionSource(directory: { .init(temp.url.path) }, status: { status.directory })
    let terminal = terminal(nativeID: "fixture-session", status: "blocked")
    let registry = SessionRegistry(refreshInterval: .seconds(120))
    await registry.register(terminal.source)
    await registry.register(pi)
    await registry.start()
    defer { Task { await registry.stop() } }
    let id = "herdr:w1:p1"
    #expect(await registry.session(id)?.state == .unknown)
    try status.publish("agent_start", prompt: "confirm")
    await registry.refresh(sourceID: "pi")
    let pane = try #require(await registry.session(id))
    #expect(await registry.sessions.count == 1)
    #expect(pane.state == .needsYou(reason: .permission) && pane.statusSource == .hook)
    #expect(pane.capabilities.isDisjoint(with: [.readTranscript, .answerPermission]))
    _ = try temp.write("hello.jsonl", Fixture.data("synthetic/pi/hello.jsonl"))
    try status.publish("agent_settled")
    await registry.refresh(sourceID: "pi")
    #expect(await registry.session(id)?.state == .idle)
    #expect(try await registry.transcript(sessionID: id, limit: 1).last?.text == "Green")
    let copy = try temp.write("copy.jsonl", Fixture.data("synthetic/pi/hello.jsonl"))
    await registry.refresh(sourceID: "pi")
    #expect(await registry.session(id)?.state == .idle)
    #expect(await registry.sessions.count == 3)
    await #expect(throws: SourceError.notSupported) { try await registry.transcript(sessionID: id, limit: 1) }
    try FileManager.default.removeItem(at: copy)
    try status.writer.close()
    await registry.refresh(sourceID: "pi")
    #expect(await registry.session(id)?.state == .unknown)
    #expect(await registry.sessions.count == 1)
  }

  @Test func storedPathsCannotOpenFilesOrInvokeGit() async throws {
    let world = try PiConformance.world(withHistory: true)
    defer { world.cleanup() }
    let row = try #require(try await world.source.discover().first)
    let runner = FakeCommandRunner { _ in
      Issue.record("An archived path reached the command runner")
      return nil
    }
    let changes = ChangesService(runner: runner)
    await #expect(throws: ChangesService.notAWorktree) { try await changes.changes(for: row) }
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let files = AttachmentService(store: .init(dataDirectory: temp.url), changes: changes)
    await #expect(throws: SourceError.notSupported) {
      try await files.read(.init(path: "notes.txt"), session: row) {
        Issue.record("A transcript was used as file authority")
        return []
      }
    }
  }

  private func terminal(
    nativeID: String?,
    identityAgent: String = "pi",
    status: String = "working"
  ) -> (source: HerdrSource, transport: FakeHerdrTransport) {
    var pane: [String: Any] = [
      "pane_id": "w1:p1", "agent": "pi", "agent_status": status, "cwd": "/work/feature",
    ]
    if let nativeID {
      pane["agent_session"] = ["agent": identityAgent, "kind": "id", "value": nativeID]
    }
    let transport = FakeHerdrTransport(replies: [
      "pane.list": JSONTest.data(["result": ["panes": [pane]]]),
      "agent.list": JSONTest.data(["result": ["agents": []]]),
    ])
    return (HerdrSource(transport: transport), transport)
  }
}
