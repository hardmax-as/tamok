import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct OpenCodeIsolationTests {
  @Test func aHeldClaudeRequestCannotBeAnsweredFromAnotherAgentsRow() async throws {
    let broker = PermissionBroker(timeout: .seconds(30))
    let registry = SessionRegistry(broker: broker)
    let fixture = FixtureSource(id: "opencode")
    await fixture.add(SessionSummary(
      id: "ses_example", title: "Unrelated", agent: "opencode", agentSessionID: "ses_example", source: "opencode",
      cwd: "/example", state: .idle, statusSource: .programStatus, updatedAt: .now, capabilities: [.readTranscript]
    ))
    await registry.register(fixture)
    await registry.start()
    defer { Task { await registry.stop() } }
    let hook = ClaudePermissionHook(
      sessionID: "ses_example", cwd: "/example", toolName: "Read", toolInput: .object([:])
    )
    let hold = Task { await broker.hold(hook, zmxSession: "ses_example") }
    defer { hold.cancel() }
    let hookID = "hook:ses_example"
    try await eventually { await registry.session(hookID)?.state == .needsYou(reason: .permission) }
    let advisory = try #require(await registry.session(hookID))
    #expect(advisory.pendingPermission == nil && !advisory.capabilities.contains(.answerPermission))
    let request = try #require(await broker.held.first?.request.id)
    let row = try #require(await registry.session("opencode:ses_example"))
    #expect(row.state == .idle && row.pendingPermission == nil && !row.capabilities.contains(.answerPermission))
    guard case .stale = await registry.permissionOwner(sessionID: row.id, permissionID: request) else {
      Issue.record("The foreign session must refuse this broker request")
      return
    }
    #expect(await broker.owns(permissionID: request))
    let unidentified = SessionSummary(
      id: "tmux:pane", title: "Other", agent: "claude", source: "tmux", cwd: "/example", state: .idle,
      statusSource: .heuristic, updatedAt: .now
    )
    #expect(await registry.match(
      agent: .claude, agentSessionID: "ses_example", zmxSession: nil, cwd: "/example", heldPermission: true,
      in: [unidentified.id: unidentified]
    ) == nil)
  }

  @Test func titleRedactsTheWholeCredentialBeforeTheWireLimit() {
    let secret = "fixturePasswordAcrossTheBoundary"
    let prefix = String(repeating: "x", count: 149)
    let row = OpenCodeRecords.Session(
      location: .init(directory: "/fixture"), id: "ses_example", title: prefix + secret, model: nil,
      time: .init(created: 0, updated: 0, busy: nil, idle: nil), outcome: nil
    )
    #expect(row.summary(state: .idle, credentials: .init(password: secret)).title == prefix + "[redacted]")
  }

  @Test func slowLocationsTakeTurnsAcrossRefreshes() async throws {
    let clock = Mutex(ContinuousClock.now)
    let api = OpenCodeSource(now: { clock.withLock { $0 } }, read: { path in
      if path.hasPrefix("/api/session?") {
        let rows: [[String: Any]] = (0 ..< 6).map {
          ["id": "ses_\($0)", "location": ["directory": "/repo\($0)"], "time": ["created": 1, "updated": 1]]
        }
        return try JSONSerialization.data(withJSONObject: ["data": rows])
      }
      let index = try String(#require(path.last))
      clock.withLock { $0 += .seconds(5) }
      let pending = path.hasPrefix("/api/form") ? [["id": "form", "sessionID": "ses_" + index]] : []
      return try JSONSerialization.data(withJSONObject: ["location": ["directory": "/repo" + index], "data": pending])
    })
    var seen: Set<String> = []
    for _ in 0 ..< 3 {
      let rows = try await api.discover()
      let asking = rows.filter { $0.state == .needsYou(reason: .question) }
      #expect(asking.count == 2 && rows.filter { $0.state == .unknown }.count == 4)
      seen.formUnion(asking.map(\.id))
    }
    #expect(seen.count == 6)
  }
}
