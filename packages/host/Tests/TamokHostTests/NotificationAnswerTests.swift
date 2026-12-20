import Foundation
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

extension HostHookAndAuthTests {
  @Test func aTypedNotificationReplyReturnsToTheHeldQuestionOnce() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.addIdentifiedSession("abc123")
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    let body = try hookFixture("permission-request-ask-user-question")
    let held = Task { try await host.post("/hooks/claude/permission-request", body: body) }
    let row = try await client
      .receive { $0.updatedSession.flatMap { $0.pendingPermission?.tool == "AskUserQuestion" ? $0 : nil } }
    let bound = try #require(PushActionBinding(row)?.answerID)
    let text = "Please use SwiftUI"
    try await client.send(.answerPermission(
      requestId: "reply",
      sessionId: row.id,
      permissionId: bound,
      decision: .answer(text)
    ))
    #expect(try await client.receive { $0.writeResult("reply") } == .some(nil))
    let result = try await JSONDecoder().decode(JSONValue.self, from: held.value.0)
    #expect(result["hookSpecificOutput"]?["decision"]?["updatedInput"]?["answers"]?["Which framework?"] ==
      .string(text))
    try await client.send(.answerPermission(
      requestId: "again",
      sessionId: row.id,
      permissionId: bound,
      decision: .answer(text)
    ))
    let stale = try #require(try await client.receive { $0.writeResult("again") })
    #expect(stale.code == .stalePrompt)
    #expect(await host.fixture.recordedInput.isEmpty)
  }

  @Test func theNotificationCanDenyOnlyItsOwnInvocationAndCannotDirectlyApprove() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.addIdentifiedSession("codex-214", agent: .codex)
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    let body = try Fixture.data("synthetic/hooks/codex-permission-patch.json")
    func start() -> Task<(Data, HTTPURLResponse), any Error> {
      Task { try await host.post("/hooks/codex/permission-request", body: body) }
    }
    let first = start()
    let original = try await client
      .receive { $0.updatedSession.flatMap { $0.pendingPermission?.tool == "apply_patch" ? $0 : nil } }
    let old = try #require(PushActionBinding(original)?.answerID)
    _ = try await host.post(
      "/hooks/codex/event",
      body: Data(#"{"hook_event_name":"Stop","session_id":"codex-214"}"#.utf8)
    )
    #expect(try await first.value.0.isEmpty)
    let next = start()
    let replacement = try await client.receive { frame -> SessionSummary? in
      guard let row = frame.updatedSession, let pending = row.pendingPermission,
            pending.id != original.pendingPermission?.id else { return nil }
      return row
    }
    let current = try #require(PushActionBinding(replacement)?.answerID)
    for (id, decision): (String, PermissionDecision) in [(old, .deny(message: nil)), (current, .allow)] {
      let requestID = UUID().uuidString
      let code: WireErrorCode = id == old ? .stalePrompt : .refused
      try await client.send(.answerPermission(
        requestId: requestID,
        sessionId: replacement.id,
        permissionId: id,
        decision: decision
      ))
      let error = try #require(try await client.receive { $0.writeResult(requestID) })
      #expect(error.code == code)
    }
    try await client.send(.answerPermission(
      requestId: "deny",
      sessionId: replacement.id,
      permissionId: current,
      decision: .deny(message: nil)
    ))
    #expect(try await client.receive { $0.writeResult("deny") } == .some(nil))
    let result = try await JSONDecoder().decode(JSONValue.self, from: next.value.0)
    #expect(result["hookSpecificOutput"]?["decision"]?["behavior"] == .string("deny"))
    #expect(await host.fixture.recordedInput.isEmpty)
  }
}
