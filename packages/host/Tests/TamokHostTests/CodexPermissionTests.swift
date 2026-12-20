import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

extension HostHookAndAuthTests {
  @Test(arguments: ["Bash", "apply_patch"])
  func missingOrMalformedCodexOperationsNeverProduceAnApprovableManifest(tool: String) async throws {
    for input: JSONValue in [
      .object([:]),
      .object(["command": .number(3)]),
      .object(["command": .string("  ")]),
      .array([]),
    ] {
      let broker = PermissionBroker(timeout: .seconds(10))
      let hook = ClaudePermissionHook(sessionID: "native", cwd: nil, toolName: tool, toolInput: input)
      let hold = Task { await broker.hold(hook, zmxSession: nil, agent: .codex) }
      try await eventually { await !broker.held.isEmpty }
      let request = try #require(await broker.held.first?.request)
      #expect(request.requiresMacReview && request.pages == nil)
      await #expect(throws: WireError.self) { try await broker.resolve(
        permissionID: request.id,
        decision: .allow,
        reviewedDigest: "fully-read"
      ) }
      try await broker.resolve(permissionID: request.id, decision: .deny(message: nil))
      _ = await hold.value
    }
  }

  @Test func aStructuredCodexPatchReturnsOnlyToTheCallbackThePhoneReviewed() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.addIdentifiedSession("codex-214", agent: .codex)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    let body = try Fixture.data("synthetic/hooks/codex-permission-patch.json")
    let callback = try #require(HookForwarder.request(
      agent: "codex", arguments: [
        "PermissionRequest",
        "--socket",
        HookSocket.address(directory: host.runtime.config.dataDirectory).path,
      ],
      stdin: body, environment: [:]
    ))
    let first = Task { await HookForwarder.forward(callback) }
    let original = try await client.receive { $0.updatedSession?.pendingPermission }
    let stop = Data(#"{"hook_event_name":"Stop","session_id":"codex-214"}"#.utf8)
    _ = try await host.post("/hooks/codex/event", body: stop)
    #expect(await first.value.isEmpty)
    let second = Task { await HookForwarder.forward(callback) }
    let row = try await client.receive { frame in
      frame.updatedSession.flatMap { row in
        guard let pending = row.pendingPermission, pending.id != original.id else { return nil as SessionSummary? }
        return row
      }
    }
    let current = try #require(row.pendingPermission)
    #expect(row.agent == "codex" && current.detail.contains("*** Add File: note"))
    #expect(current.evidenceComplete == true && current.id.hasSuffix(ApprovalEvidence.hash(body)))
    try await client.send(.answerPermission(
      requestId: "replaced",
      sessionId: row.id,
      permissionId: original.id,
      decision: .allow
    ))
    let stale = try #require(try await client.receive { $0.writeResult("replaced") })
    #expect(stale.code == .stalePrompt)
    try await client.send(.answerPermission(
      requestId: "allow",
      sessionId: row.id,
      permissionId: current.id,
      decision: .allow
    ))
    #expect(try await client.receive { $0.writeResult("allow") } == .some(nil))
    let reply = try await JSONDecoder().decode(JSONValue.self, from: second.value)
    #expect(reply["hookSpecificOutput"]?["decision"] == .object(["behavior": .string("allow")]))
    #expect(await host.fixture.recordedInput.isEmpty)
  }
}
