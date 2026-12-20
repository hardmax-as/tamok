import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CodexTUIBindingTests {
  static let sibling = "019d0000-0000-7000-8000-00000000000b"
  let port: UInt16 = 49152

  static func page(_ values: [JSONValue], more: Bool = false) -> JSONValue {
    .object(["data": .array(values), "nextCursor": more ? .string("more") : .null])
  }

  static func status(
    origin: String = "http://127.0.0.1:49152", name: String = "codex_tui", state: String = "connected",
    plugin: JSONValue = .null, environment: JSONValue = .null
  ) -> JSONValue {
    .object([
      "name": .string(name),
      "httpOrigin": .string(origin),
      "runtimeStatus": .string(state),
      "pluginId": plugin,
      "environmentId": environment,
    ])
  }

  @Test func onlyAnExactLocalRegistrationAndListenerIdentifyOneThread() throws {
    var inventory = CodexTUIInventory()
    try inventory.record(Self.page([Self.status()]), thread: AgentHome.threadID)
    #expect(inventory.binding(listeners: [port])?.thread == AgentHome.threadID)
    #expect(inventory.binding(listeners: [port + 1]) == nil)
    try inventory.record(Self.page([Self.status(origin: "http://127.0.0.1:49153")]), thread: Self.sibling)
    #expect(inventory.binding(listeners: [port, port + 1]) == nil)
    try inventory.record(Self.page([Self.status()]), thread: Self.sibling)
    #expect(inventory.binding(listeners: [port]) == nil)
    for status in [
      Self.status(state: "disconnected"),
      Self.status(plugin: .string("example")),
      Self.status(environment: .string("remote")),
    ] {
      var rejected = CodexTUIInventory()
      try rejected.record(Self.page([status]), thread: AgentHome.threadID)
      #expect(rejected.binding(listeners: [port]) == nil)
    }
  }

  @Test(arguments: [
    "http://localhost:49152", "https://127.0.0.1:49152", "http://127.0.0.1:49152/tool",
    "http://127.0.0.1:49152@other.invalid", "http://0.0.0.0:49152", "http://127.0.0.1:049152",
    "http://127.0.0.1:0", "http://127.0.0.1:65536",
  ])
  func neverFollowsASessionSuppliedOrigin(_ origin: String) {
    var inventory = CodexTUIInventory()
    #expect(throws: URLError.self) {
      try inventory.record(Self.page([Self.status(origin: origin)]), thread: AgentHome.threadID)
    }
  }

  private struct Replies: CodexTUIMetadataRPC {
    var pages: [JSONValue]
    mutating func call(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
      guard !pages.isEmpty else { throw URLError(.networkConnectionLost) }
      if method == "mcpServerStatus/list" {
        #expect(params["serverName"] == .string("codex_tui"))
        #expect(params["detail"] == .string("toolsAndAuthOnly"))
      } else {
        #expect(method == "thread/loaded/list")
      }
      return pages.removeFirst()
    }
  }

  @Test func partialOrChangingScansDiscardEveryMatch() async throws {
    let id = JSONValue.string(AgentHome.threadID)
    let ids = Self.page([id])
    let status = Self.page([Self.status()])
    var valid = Replies(pages: [ids, status, ids, status, ids])
    #expect(try await CodexTUIControl.inventory(using: &valid).binding(listeners: [port])?.thread == AgentHome.threadID)
    let cases = [
      [ids, status, ids, Self.page([Self.status(origin: "http://127.0.0.1:49153")]), ids],
      [Self.page([id], more: true)], [ids, Self.page([Self.status()], more: true)], [ids, status],
      [ids, status, Self.page([.string(Self.sibling)])], [ids, Self.page([Self.status(name: "other")])],
      [Self.page([id, id])], [Self.page(Array(repeating: id, count: CodexTUIInventory.limit + 1))],
      [ids, .object(["data": .array([])])], [Self.page([id, .string(Self.sibling)]), status],
    ]
    for pages in cases {
      var rpc = Replies(pages: pages)
      await #expect(throws: URLError.self) { _ = try await CodexTUIControl.inventory(using: &rpc) }
    }
  }

  @Test func directWriterSkipsTheDaemonAndEveryDiscoveryPassUsesOneInventory() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    _ = try home.temp.write("codex/thread-writer-locks/example.lock", "")
    let path = try #require(await home.codex().rolloutPath(threadID: AgentHome.threadID))
    let process = CodexProcess(pid: AgentHome.codexPid, cwd: AgentHome.codexCwd, startedAt: Date())
    let reads = Mutex(0), probes = Mutex(0)
    var config = CodexEnricher.Configuration(baseDirectory: home.codexDirectory)
    config.tuiListeners = { _ in probes.withLock { $0 += 1 }; return [49152] }
    config.tuiInventory = { _ in
      reads.withLock { $0 += 1 }
      return CodexTUIInventory(ports: [49152: .connected(AgentHome.threadID)])
    }
    let enricher = CodexEnricher(configuration: config)
    let direct = await enricher.enrich(processes: [process], writablePaths: [process.pid: [path]], mode: .terminal)
    #expect(direct[process.pid]?.agentSessionID == AgentHome.threadID)
    #expect(reads.withLock { $0 } == 0 && probes.withLock { $0 } == 0)
    for _ in 0 ..< 3 {
      let scan = await enricher.enrich(processes: [process], writablePaths: [:], mode: .terminal)
      #expect(scan[process.pid]?.codexTUIPort == port)
    }
    #expect(reads.withLock { $0 } == 3)
    _ = await enricher.enrich(processes: [process], writablePaths: [:], mode: .verifyTerminalIdentity)
    #expect(reads.withLock { $0 } == 4)
  }

  @Test func subagentRegistrationAndMismatchedRootStayReadOnly() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    _ = try home.temp.write("codex/thread-writer-locks/example.lock", "")
    let path = try #require(await home.codex().rolloutPath(threadID: AgentHome.threadID))
    let process = CodexProcess(pid: AgentHome.codexPid, cwd: AgentHome.codexCwd, startedAt: Date())
    var config = CodexEnricher.Configuration(baseDirectory: home.codexDirectory)
    config.tuiListeners = { _ in [49152] }
    config.tuiInventory = { _ in .init(ports: [49152: .connected(AgentHome.threadID)]) }
    let enricher = CodexEnricher(configuration: config)
    let variants: [[String: Any]] = [
      ["parent_thread_id": Self.sibling], ["source": ["subagent": [:]]], ["agent_path": "/root/worker"],
      ["source": ["subAgent": [:]]], ["thread_source": "subagent"], ["cwd": "/other"], ["id": Self.sibling],
    ]
    for extra in variants {
      let payload = ["id": AgentHome.threadID, "cwd": AgentHome.codexCwd].merging(extra) { _, new in new }
      let line = JSONTest.line(["type": "session_meta", "payload": payload])
      try Data((line + "\n").utf8).write(to: URL(filePath: path))
      let scan = await enricher.enrich(processes: [process], writablePaths: [:], mode: .verifyTerminalIdentity)
      #expect(scan[process.pid]?.agentSessionID == nil)
    }
  }
}
