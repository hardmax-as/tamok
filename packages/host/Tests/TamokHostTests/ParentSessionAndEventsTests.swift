import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// End-to-end tests for `--parent <session-id>` metadata linking, auto-pruning, and read-only `/cli/events` NDJSON.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct ParentSessionAndEventsTests {
  private func fixtureHost(_ directory: URL) async throws -> TestHost {
    let repos = RepoCatalogSource { date in RepoCatalogReading(catalog: RepoCatalog(
      repos: [RepoEntry(id: directory.path, name: "Hierarchy test", kind: .folder)], asOf: date
    )) }
    let host = try await TestHost.start(fixtureCode: "PARENTE1", repos: repos)
    await repos.poll()
    return host
  }

  private func client(_ host: TestHost) -> TamokCLI.Client {
    TamokCLI.Client(directory: host.runtime.config.dataDirectory)
  }

  @Test func parentSessionIdValidationCapsLengthAndRejectsControlOrWhitespace() {
    #expect(ParentSessionID.validate("zmx:lead-1") == "zmx:lead-1")
    #expect(ParentSessionID.validate(String(repeating: "a", count: 256)) != nil)
    #expect(ParentSessionID.validate(String(repeating: "a", count: 257)) == nil)
    #expect(ParentSessionID.validate("") == nil)
    #expect(ParentSessionID.validate("zmx:lead 1") == nil)
    #expect(ParentSessionID.validate("zmx:lead\n1") == nil)
    #expect(ParentSessionID.validate("zmx:lead\u{1B}1") == nil)
    #expect(ParentSessionID.validate("zmx:lead\u{9B}1") == nil)
  }

  @Test func parentStorePersistsAndAutoPrunesEndedChildren() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = Date(timeIntervalSince1970: 1000)
    var store = ParentSessionStore(directory: directory)
    try store.record(childId: "zmx:w1", parentId: "zmx:lead", isLive: true, at: now)
    #expect(throws: WireError.self) {
      try store.record(childId: "zmx:lead", parentId: "zmx:w1", isLive: true, at: now)
    }
    #expect(throws: WireError.self) {
      try store.record(childId: "zmx:x", parentId: "zmx:x", isLive: true, at: now)
    }

    var reloaded = ParentSessionStore(directory: directory)
    #expect(reloaded.parent(of: "zmx:w1") == "zmx:lead")

    var sessions: [String: SessionSummary] = [
      "zmx:lead": SessionSummary(
        id: "zmx:lead", title: "Lead", agent: "claude", source: "zmx", cwd: nil,
        state: .working, statusSource: .hook, updatedAt: now
      ),
      "zmx:w1": SessionSummary(
        id: "zmx:w1", title: "Worker", agent: "codex", source: "zmx", cwd: nil,
        state: .working, statusSource: .hook, updatedAt: now
      ),
    ]
    reloaded.apply(to: &sessions, at: now)
    #expect(sessions["zmx:w1"]?.parentSessionId == "zmx:lead")
    #expect(sessions["zmx:lead"]?.parentSessionId == nil)

    // Once the child disappears from live discovery, it is pruned automatically.
    sessions.removeValue(forKey: "zmx:w1")
    reloaded.apply(to: &sessions, at: now.addingTimeInterval(5))
    #expect(reloaded.parent(of: "zmx:w1") == nil)
    let afterPrune = ParentSessionStore(directory: directory)
    #expect(afterPrune.parent(of: "zmx:w1") == nil)
  }

  @Test func startWithParentLinksChildMetadataWithoutWritingToParent() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = try await fixtureHost(directory)
    defer { Task { await host.stop() } }

    let parentId = "fixture:docs"
    let request = LocalCommand.CLIStartRequest(
      requestId: "cli-parent-1", path: directory.path, newBranch: nil,
      agent: .codex, brief: "Run unit checks", target: nil, parentSessionId: parentId
    )
    let result = try await client(host).post("/cli/start", request, as: StartSessionResult.self)
    #expect(result.error == nil)
    let childId = try #require(result.sessionId)
    let child = try #require(await host.runtime.registry.session(childId))
    #expect(child.parentSessionId == parentId)

    // `tamok ls --json` includes parentSessionId on the child row.
    let rows = try await client(host).post("/cli/sessions", [String: String](), as: [LocalCommand.SessionRow].self)
    let childRow = try #require(rows.first { $0.id == childId })
    #expect(childRow.parentSessionId == parentId)

    // Non-negotiable: parent session received ZERO writes (no sendText/sendKey/answerPermission on parentId).
    let audit = await host.runtime.audit.entries()
    #expect(audit.allSatisfy { $0.sessionId != parentId })
  }

  @Test func startWithUnknownParentFailsClearlyWithoutStartingChild() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = try await fixtureHost(directory)
    defer { Task { await host.stop() } }

    let beforeCount = await host.runtime.registry.sessions.count
    let bad = LocalCommand.CLIStartRequest(
      requestId: "cli-bad-parent", path: directory.path, newBranch: nil,
      agent: .codex, brief: "Should fail", target: nil, parentSessionId: "fixture:does-not-exist"
    )
    await #expect(throws: LocalCommand.Failure.self) {
      _ = try await client(host).post("/cli/start", bad, as: StartSessionResult.self)
    }
    let afterCount = await host.runtime.registry.sessions.count
    #expect(afterCount == beforeCount)
  }

  @Test func eventsStreamEmitsStructuredNDJSONAndHonorsLimitAndStateTransitions() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = try await fixtureHost(directory)
    defer { Task { await host.stop() } }

    // 1) `--once` (limit: 1) emits exactly one valid NDJSON line from the live snapshot and exits cleanly.
    let onceLines = Mutex<[String]>([])
    let exitCode = try await TamokCLI.execute(.events(json: true, limit: 1), client: client(host)) { line in
      onceLines.withLock { $0.append(line) }
    }
    #expect(exitCode == 0)
    let capturedOnce = onceLines.withLock { $0 }
    #expect(capturedOnce.count == 1)
    let firstEvent = try WireCoding.decoder().decode(LocalCommand.CLIEvent.self, from: Data(capturedOnce[0].utf8))
    #expect(firstEvent.type == .sessionAdded)
    #expect(firstEvent.session?.id == firstEvent.sessionId)

    // 2) Live transition stream (`snapshot=0`, `limit=1`) emits `state_changed` on a hook state change.
    let liveLines = Mutex<[String]>([])
    let streamTask = Task {
      try await client(host).streamEvents(limit: 1, includeSnapshot: false) { line in
        liveLines.withLock { $0.append(line) }
      }
    }
    try await Task.sleep(for: .milliseconds(100))
    await host.runtime.registry.record(HookSignal(
      agentSessionID: "docs-session",
      agent: .codex,
      cwd: "/Users/example/dev/tamok",
      state: .working,
      at: Date()
    ))
    try await streamTask.value
    let capturedLive = liveLines.withLock { $0 }
    #expect(capturedLive.count == 1)
    let transition = try WireCoding.decoder().decode(LocalCommand.CLIEvent.self, from: Data(capturedLive[0].utf8))
    #expect([LocalCommand.CLIEventKind.stateChanged, .sessionAdded, .sessionUpdated].contains(transition.type))
    #expect(!capturedLive[0].contains("\n"))
  }
}
