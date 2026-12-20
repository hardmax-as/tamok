import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct OpenCodeControlTests {
  private static let noPending = Data(#"{"location":{"directory":"/example/project"},"data":[]}"#.utf8)
  private static let sessionID = "ses_example"
  private static let permissionID = "per_example"

  private struct WriteCall: Equatable, Sendable {
    let route: String
    let body: String?
  }

  @Test func writableSourceSendsPromptsInterruptsAndVerifiedPermissionReplies() async throws {
    let writes = Mutex<[WriteCall]>([])
    let livePermission = try Mutex<Data>(Fixture.data("real/opencode/permission.json"))
    let singlePermission = Mutex<Data>(Data(#"""
    {"id":"per_example","sessionID":"ses_example","action":"inspect","resources":["sample.txt"]}
    """#.utf8))
    let source = OpenCodeSource(
      read: { path in
        switch path {
        case "/api/session?limit=50&order=desc&archived=false":
          try Fixture.data("real/opencode/session.json")
        case "/api/permission/request?location%5Bdirectory%5D=%2Fexample%2Fproject":
          livePermission.withLock { $0 }
        case "/api/form?location%5Bdirectory%5D=%2Fexample%2Fproject":
          Self.noPending
        case "/api/session/ses_example/permission/per_example":
          singlePermission.withLock { $0 }
        default:
          throw URLError(.badURL)
        }
      },
      write: { route, body in
        let text = body.flatMap { String(bytes: $0, encoding: .utf8) }
        writes.withLock { $0.append(WriteCall(route: route, body: text)) }
        return Data()
      }
    )

    let rows = try await source.discover()
    let row = try #require(rows.first)
    #expect(row.capabilities == [.readTranscript, .sendText, .sendKeys, .answerPermission])
    let pending = try #require(row.pendingPermission)
    #expect(pending.id == Self.permissionID)
    #expect(pending.tool == "inspect")
    #expect(pending.detail == "sample.txt")
    #expect(pending.evidenceComplete == true)

    try await source.send(text: "Continue with the parser tests", sessionID: Self.sessionID)
    try await source.send(key: .ctrlC, sessionID: Self.sessionID)
    try await source.send(key: .escape, sessionID: Self.sessionID)
    await #expect(throws: SourceError.notSupported) {
      try await source.send(key: .enter, sessionID: Self.sessionID)
    }

    try await source.answer(permissionID: Self.permissionID, decision: .allow, sessionID: Self.sessionID)
    let recorded = writes.withLock { $0 }
    #expect(recorded.count == 4)
    #expect(recorded[0].route == "/api/session/ses_example/prompt")
    #expect(recorded[0].body?.contains("Continue with the parser tests") == true)
    #expect(recorded[1] == WriteCall(route: "/api/session/ses_example/interrupt", body: nil))
    #expect(recorded[2] == WriteCall(route: "/api/session/ses_example/interrupt", body: nil))
    #expect(recorded[3].route == "/api/session/ses_example/permission/per_example/reply")
    #expect(recorded[3].body?.contains(#""decision":"once""#) == true)
  }

  @Test func changedPermissionRefusesApprovalAndNeverPostsReply() async throws {
    let writes = Mutex<[WriteCall]>([])
    let source = OpenCodeSource(
      read: { path in
        switch path {
        case "/api/session?limit=50&order=desc&archived=false":
          try Fixture.data("real/opencode/session.json")
        case "/api/permission/request?location%5Bdirectory%5D=%2Fexample%2Fproject":
          try Fixture.data("real/opencode/permission.json")
        case "/api/form?location%5Bdirectory%5D=%2Fexample%2Fproject":
          Self.noPending
        case "/api/session/ses_example/permission/per_example":
          // Same ID reused for a different action/resource after discover().
          Data(#"""
          {"id":"per_example","sessionID":"ses_example","action":"bash","resources":["rm -rf /tmp/example"]}
          """#.utf8)
        default:
          throw URLError(.badURL)
        }
      },
      write: { route, body in
        writes
          .withLock { $0.append(WriteCall(route: route, body: body.flatMap { String(bytes: $0, encoding: .utf8) })) }
        return Data()
      }
    )

    _ = try await source.discover()
    await #expect(throws: SourceError.stalePrompt) {
      try await source.answer(permissionID: Self.permissionID, decision: .allow, sessionID: Self.sessionID)
    }
    #expect(writes.withLock { $0 }.isEmpty)
  }

  @Test func denyPostsRejectWithMessageAndRejectsInvalidIDs() async throws {
    let writes = Mutex<[WriteCall]>([])
    let source = OpenCodeSource(
      read: { path in
        switch path {
        case "/api/session?limit=50&order=desc&archived=false":
          try Fixture.data("real/opencode/session.json")
        case "/api/permission/request?location%5Bdirectory%5D=%2Fexample%2Fproject":
          try Fixture.data("real/opencode/permission.json")
        case "/api/form?location%5Bdirectory%5D=%2Fexample%2Fproject":
          Self.noPending
        case "/api/session/ses_example/permission/per_example":
          Data(#"""
          {"data":{"id":"per_example","sessionID":"ses_example","action":"inspect","resources":["sample.txt"]}}
          """#.utf8)
        default:
          throw URLError(.badURL)
        }
      },
      write: { route, body in
        writes
          .withLock { $0.append(WriteCall(route: route, body: body.flatMap { String(bytes: $0, encoding: .utf8) })) }
        return Data()
      }
    )

    _ = try await source.discover()
    try await source.answer(
      permissionID: Self.permissionID,
      decision: .deny(message: "Use read-only check instead"),
      sessionID: Self.sessionID
    )
    let recorded = writes.withLock { $0 }
    #expect(recorded.count == 1)
    #expect(recorded[0].route == "/api/session/ses_example/permission/per_example/reply")
    #expect(recorded[0].body?.contains(#""decision":"reject""#) == true)
    #expect(recorded[0].body?.contains("Use read-only check instead") == true)

    await #expect(throws: SourceError.unknownSession("../etc")) {
      try await source.send(text: "hi", sessionID: "../etc")
    }
    await #expect(throws: SourceError.stalePrompt) {
      try await source.answer(permissionID: "bad_id", decision: .allow, sessionID: Self.sessionID)
    }
  }

  @Test func openCodeResumeLaunchUsesSessionFlagAndValidatesPrefix() throws {
    let launch = try AgentLaunch(
      cwd: "/example/project",
      agent: .opencode,
      brief: "Finish tests",
      conversationId: "ses_abc123"
    )
    #expect(launch.arguments == ["opencode", "--session", "ses_abc123"])
    #expect(launch.brief == "Finish tests")

    let resumeOnly = try AgentLaunch(
      cwd: "/example/project",
      agent: .opencode,
      brief: "",
      conversationId: "ses_abc123"
    )
    #expect(resumeOnly.arguments == ["opencode", "--session", "ses_abc123"])
    #expect(resumeOnly.brief.isEmpty)

    #expect(throws: WireError.self) {
      _ = try AgentLaunch(cwd: "/example/project", agent: .opencode, brief: "", conversationId: "not_a_ses_id")
    }
  }

  @Test func repliesToVerifiedOpenCodeFormsAndSwitchesModel() async throws {
    let writes = Mutex<[WriteCall]>([])
    let formJSON = """
    {"id":"frm_choice1","sessionID":"ses_example","title":"Cache backend",\
    "prompt":"Which backend?","options":["Redis","SQLite"]}
    """
    let formList = Data(#"{"location":{"directory":"/example/project"},"data":[\#(formJSON)]}"#.utf8)
    let liveForm = Mutex<Data>(Data(formJSON.utf8))
    let source = OpenCodeSource(
      read: { path in
        switch path {
        case "/api/session?limit=50&order=desc&archived=false":
          try Fixture.data("real/opencode/session.json")
        case "/api/permission/request?location%5Bdirectory%5D=%2Fexample%2Fproject":
          Self.noPending
        case "/api/form?location%5Bdirectory%5D=%2Fexample%2Fproject":
          formList
        case "/api/session/ses_example/form/frm_choice1":
          liveForm.withLock { $0 }
        default:
          throw URLError(.badURL)
        }
      },
      write: { route, body in
        writes
          .withLock { $0.append(WriteCall(route: route, body: body.flatMap { String(bytes: $0, encoding: .utf8) })) }
        return Data()
      }
    )

    let row = try #require(try await source.discover().first)
    let question = try #require(row.pendingPermission)
    #expect(row.state == .needsYou(reason: .question) && question.id == "frm_choice1" && question.kind == .question)
    #expect(question.choices == ["Redis", "SQLite"])

    try await source.answer(permissionID: "frm_choice1", decision: .answer("2"), sessionID: Self.sessionID)
    try await source.setModel(
      sessionID: Self.sessionID,
      change: ModelChange(field: .model, value: "anthropic/claude-sonnet-4-6")
    )
    let recorded = writes.withLock { $0 }
    #expect(recorded.count == 2 && recorded[0].route == "/api/session/ses_example/form/frm_choice1/reply")
    #expect(recorded[0].body?.contains(#""answer":"SQLite""#) == true)
    #expect(recorded[1].route == "/api/session/ses_example/model")
    #expect(recorded[1].body?.contains(#""providerID":"anthropic""#) == true
      && recorded[1].body?.contains(#""modelID":"claude-sonnet-4-6""#) == true)

    _ = try await source.discover()
    liveForm.withLock {
      $0 = Data(#"{"id":"frm_choice1","sessionID":"ses_example","prompt":"Mutated","options":["Delete"]}"#.utf8)
    }
    await #expect(throws: SourceError.stalePrompt) {
      try await source.answer(permissionID: "frm_choice1", decision: .answer("1"), sessionID: Self.sessionID)
    }
  }

  @Test func parsesOpenCodeUsageLimitsPayload() {
    let now = Date(timeIntervalSince1970: 1_795_858_200)
    let payload = Data(#"""
    {"go":{"fiveHour":{"used":42,"limit":100,"resetsAt":"2026-12-16T00:00:00Z"},"weekly":{"percentUsed":18.5}}}
    """#.utf8)
    let windows = OpenCodeUsageReader.parse(payload, now: now)
    #expect(windows.count == 2)
    #expect(windows.allSatisfy { $0.agent == "opencode" && $0.plan == "go" })
    #expect(windows.first { $0.windowMinutes == 300 }?.percentUsed == 42)
    #expect(windows.first { $0.windowMinutes == 10080 }?.percentUsed == 18.5)
  }
}
