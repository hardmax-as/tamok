import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Answers herdr requests from fixtures (schema-derived: herdr's server was not running when the
/// format was checked; docs/versions/2026-11-27-herdr-socket-api.md). Records every request.
final class FakeHerdrTransport: HerdrTransport {
  let available: Bool
  private let replies: [String: Data]
  private let log = Mutex<[Data]>([])

  init(available: Bool = true, replies: [String: Data]) {
    self.available = available
    self.replies = replies
  }

  func isAvailable() -> Bool {
    available
  }

  func request(_ line: Data) async throws -> Data {
    log.withLock { $0.append(line) }
    let object = JSONTest.object(line) ?? [:]
    guard let method = object["method"] as? String, let reply = replies[method] else {
      throw HerdrError.unavailable
    }
    return reply
  }

  /// Every request sent, in order.
  var sent: [[String: Any]] {
    log.withLock { $0 }.compactMap(JSONTest.object)
  }

  /// Methods and params sent, in order (JSON round-tripped so tests can compare plain values).
  var methods: [String] {
    sent.compactMap { $0["method"] as? String }
  }

  func params(_ method: String) -> [[String: Any]] {
    sent.filter { $0["method"] as? String == method }.compactMap { $0["params"] as? [String: Any] }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HerdrParserTests {
  @Test func paneListFixtureMatchesTheSchemaFields() throws {
    let object = try #require(try JSONTest.object(Fixture.data("synthetic/herdr/pane-list.json")))
    let panes = try #require((object["result"] as? [String: Any])?["panes"] as? [[String: Any]])
    for pane in panes {
      for key in ["pane_id", "terminal_id", "workspace_id", "tab_id", "focused", "agent_status", "revision"] {
        #expect(pane[key] != nil, "PaneInfo requires \(key) (herdr api schema --json, protocol 22)")
      }
    }
  }

  @Test func parsesPanesAgentsAndReads() throws {
    let panes = try HerdrParsers.panes(Fixture.data("synthetic/herdr/pane-list.json"))
    #expect(panes.map(\.paneId) == ["w1:p1", "w1:p2", "w2:p1"])
    #expect(panes[0].state == .needsYou(reason: .permission))
    #expect(panes[0].sessionAgent == "claude" && panes[0].sessionKind == "id")
    #expect(panes[1].state == .working)
    #expect(panes[2].agent == nil)
    let agents = try HerdrParsers.panes(Fixture.data("synthetic/herdr/agent-list.json"))
    #expect(agents.filter(\.screenDetectionSkipped).map(\.paneId) == ["w1:p1"])
    let text = try HerdrParsers.readText(Fixture.data("synthetic/herdr/pane-read.json"))
    #expect(text.contains("Do you want to proceed?"))
    #expect(throws: HerdrError.server(code: "agent_blocked")) {
      try HerdrParsers.panes(Fixture.data("synthetic/herdr/error.json"))
    }
  }

  @Test func statusAndKeyMapping() {
    #expect(HerdrParsers.state("idle") == .idle)
    #expect(HerdrParsers.state("done") == .done)
    #expect(HerdrParsers.state("unknown") == .unknown)
    #expect(HerdrParsers.keyName(.escape) == "esc")
    #expect(HerdrParsers.keyName(.shiftTab) == "shift+tab")
    #expect(HerdrParsers.keyName(.ctrlC) == "ctrl+c")
    #expect(HerdrParsers.keyName(.three) == "3")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HerdrSourceTests {
  static func transport(available: Bool = true) throws -> FakeHerdrTransport {
    let ok = Data(#"{"id":"x","result":{"type":"ok"}}"#.utf8)
    return try FakeHerdrTransport(available: available, replies: [
      "pane.list": Fixture.data("synthetic/herdr/pane-list.json"),
      "agent.list": Fixture.data("synthetic/herdr/agent-list.json"),
      "pane.read": Fixture.data("synthetic/herdr/pane-read.json"),
      "agent.prompt": ok,
      "pane.send_text": ok,
      "pane.send_keys": ok,
    ])
  }

  @Test func noServerMeansNoSessionsAndNoRequests() async throws {
    let transport = try Self.transport(available: false)
    let source = HerdrSource(transport: transport)
    #expect(try await source.discover().isEmpty)
    #expect(transport.methods.isEmpty)
  }

  @Test func discoversPanesWithStatusSource() async throws {
    let transport = try Self.transport()
    let source = HerdrSource(transport: transport, claude: ClaudeCodeEnricher(
      configuration: .init(baseDirectory: URL(fileURLWithPath: "/nonexistent"), claudeExecutable: nil),
      runner: FakeCommandRunner { _ in nil }
    ))
    let sessions = try await source.discover()
    #expect(sessions.map(\.id) == ["herdr:w1:p1", "herdr:w1:p2", "herdr:w2:p1"])
    #expect(sessions[0].agent == "claude")
    #expect(sessions[0].title == "Fix the login bug")
    #expect(sessions[0].cwd == "/Users/example/repo/.claude/worktrees/agent-1")
    #expect(sessions[0].statusSource == .programStatus)
    #expect(sessions[0].state == .needsYou(reason: .permission))
    #expect(sessions[0].pendingPermission == nil)
    await #expect(throws: TerminalInputCheck.unavailable) {
      try await source.inputScreen(sessionID: sessions[0].id)
    }
    #expect(sessions[0].capabilities.contains(.readTranscript))
    #expect(sessions[1].title == "reviewer")
    #expect(sessions[1].statusSource == .heuristic)
    #expect(!sessions[1].capabilities.contains(.readTranscript))
    #expect(sessions[2].agent == "shell")
    #expect(sessions[2].state == .idle)
    #expect(transport.methods == ["pane.list", "agent.list"])
  }

  @Test func screenAndWrites() async throws {
    let transport = try Self.transport()
    let source = HerdrSource(transport: transport, enterDelay: .milliseconds(1))
    let screen = try await source.screen(sessionID: "herdr:w1:p1")
    #expect(screen?.vt.contains("Do you want to proceed?") == true)
    #expect(transport.params("pane.read").first?["format"] as? String == "ansi")
    #expect(transport.params("pane.read").first?["source"] as? String == "visible")

    try await source.send(text: "Yes, go ahead", sessionID: "herdr:w1:p1")
    #expect(transport.params("agent.prompt").first?["target"] as? String == "w1:p1")
    #expect(transport.params("agent.prompt").first?["text"] as? String == "Yes, go ahead")

    try await source.send(text: "ls", sessionID: "herdr:w2:p1")
    #expect(transport.params("pane.send_text").first?["text"] as? String == "ls")
    try await source.send(key: .escape, sessionID: "herdr:w1:p2")
    let keys = transport.params("pane.send_keys").compactMap { $0["keys"] as? [String] }
    #expect(keys == [["enter"], ["esc"]])
    await #expect(throws: SourceError.unknownSession("herdr:w9:p9")) {
      try await source.send(key: .enter, sessionID: "herdr:w9:p9")
    }
  }

  @Test func serverErrorsBecomeCommandFailures() async throws {
    let error = try Fixture.data("synthetic/herdr/error.json")
    let transport = try FakeHerdrTransport(replies: [
      "pane.list": Fixture.data("synthetic/herdr/pane-list.json"),
      "agent.list": Fixture.data("synthetic/herdr/agent-list.json"),
      "agent.prompt": error,
    ])
    let source = HerdrSource(transport: transport)
    await #expect(throws: SourceError.commandFailed("herdr: agent_blocked")) {
      try await source.send(text: "hi", sessionID: "herdr:w1:p1")
    }
  }

  @Test func socketTransportReportsUnavailableForMissingSocket() async {
    let transport = HerdrSocketTransport(socketPath: "/nonexistent/herdr.sock", timeoutSeconds: 1)
    #expect(!transport.isAvailable())
    await #expect(throws: HerdrError.unavailable) {
      try await transport.request(Data("{}".utf8))
    }
  }
}
