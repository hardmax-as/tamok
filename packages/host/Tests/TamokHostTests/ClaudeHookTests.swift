import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Hook payload mapping, against the shapes documented at https://code.claude.com/docs/en/hooks
/// (fixtures in Tests/Fixtures/claude-hooks).
@Suite(.timeLimit(.minutes(5)))
struct ClaudeHookTests {
  let askedAt = Date(timeIntervalSince1970: 1_800_000_000)

  func json(_ data: Data) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: data)
  }

  @Test func bashBecomesAToolUseCardWithTheCommand() throws {
    let hook = try ClaudePermissionHook.parse(hookFixture("permission-request-bash"))
    #expect(hook.sessionID == "abc123")
    #expect(hook.cwd == "/Users/example/dev/project")
    let request = hook.permissionRequest(id: "p1", askedAt: askedAt)
    #expect(request.kind == .toolUse)
    #expect(request.tool == "Bash")
    #expect(request.summary == "Remove node_modules directory")
    #expect(request.detail == "rm -rf node_modules")
    #expect(request.choices.isEmpty && request.evidenceComplete == true)
  }

  @Test func editShowsTheFileAndTheChange() throws {
    let request = try ClaudePermissionHook.parse(hookFixture("permission-request-edit"))
      .permissionRequest(id: "p1", askedAt: askedAt)
    #expect(request.summary == "Edit app.ts")
    #expect(request.detail == "/Users/example/dev/project/src/app.ts\n- const port = 3000\n+ const port = 8080")
  }

  @Test func allowAndDenyProduceTheDocumentedDecision() throws {
    let hook = try ClaudePermissionHook.parse(hookFixture("permission-request-bash"))
    let allow = try json(hook.responseBody(for: .allow))
    #expect(allow == .object([
      "hookSpecificOutput": .object([
        "hookEventName": .string("PermissionRequest"),
        "decision": .object(["behavior": .string("allow")]),
      ]),
    ]))
    let deny = try json(hook.responseBody(for: .deny(message: "Not now")))
    #expect(deny["hookSpecificOutput"]?["decision"] == .object([
      "behavior": .string("deny"),
      "message": .string("Not now"),
    ]))
    #expect(throws: HookAnswerError.notAQuestion) { try hook.responseBody(for: .answer("yes")) }
  }

  @Test func askUserQuestionBecomesAQuestionAnsweredThroughUpdatedInput() throws {
    let hook = try ClaudePermissionHook.parse(hookFixture("permission-request-ask-user-question"))
    let request = hook.permissionRequest(id: "p1", askedAt: askedAt)
    #expect(request.kind == .question)
    #expect(request.evidenceComplete == true)
    #expect(request.detail == "Which framework?\n\nFramework\n\nReact: Component library\n\nVue: Progressive framework")
    #expect(request.choices == ["React", "Vue"])

    let answer = try json(hook.responseBody(for: .answer("React")))
    let decision = answer["hookSpecificOutput"]?["decision"]
    #expect(decision?["behavior"] == .string("allow"))
    #expect(decision?["updatedInput"]?["answers"] == .object(["Which framework?": .string("React")]))
    // The original questions are echoed back unchanged.
    #expect(decision?["updatedInput"]?["questions"] == hook.toolInput["questions"])
    // A bare allow would be ignored by Claude Code, so it is refused.
    #expect(throws: HookAnswerError.needsAnswer) { try hook.responseBody(for: .allow) }
  }

  @Test func aCustomAnswerUsesTheOriginalQuestionInTheHookResponse() throws {
    let hook = try ClaudePermissionHook.parse(hookFixture("permission-request-ask-user-question"))
    let request = hook.permissionRequest(id: "p", askedAt: askedAt)
    #expect(request.question?.descriptions == ["Component library", "Progressive framework"])
    let exact = "  e\u{301}\nUse the system controls  "
    let body = try json(hook.responseBody(for: .customAnswer(exact)))
    let value = try #require(body["hookSpecificOutput"]?["decision"]?["updatedInput"]?["answers"]?["Which framework?"]?
      .stringValue)
    #expect(Array(value.utf8) == Array(exact.utf8))
  }

  @Test func aQuestionWithAnOmittedDescriptionRequiresMacReview() {
    let options: [JSONValue] = [
      .object([
        "label": .string("Accept"),
        "description": .string(String(repeating: "x", count: WireLimits.maxTextCharacters)),
      ]),
      .object(["label": .string("Decline"), "description": .string("Keep the configuration")]),
    ]
    let hook = ClaudePermissionHook(sessionID: "s", cwd: nil, toolName: "AskUserQuestion", toolInput: .object([
      "questions": .array([.object(["question": .string("Change the configuration?"), "options": .array(options)])]),
    ]))
    let request = hook.permissionRequest(id: "q", askedAt: askedAt)
    #expect(!request.detail.contains("Keep the configuration"))
    #expect(request.evidenceComplete == false && !request.permits(.answer("Accept")))
  }

  @Test func severalQuestionsAreShownButNotAnsweredNatively() throws {
    let body = #"""
    {"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion",
     "tool_input":{"questions":[{"question":"A?","options":[]},{"question":"B?","options":[]}]}}
    """#
    let request = try ClaudePermissionHook.parse(Data(body.utf8)).permissionRequest(id: "p", askedAt: askedAt)
    #expect(request.kind == .toolUse)
    #expect(request.detail == "A?\nB?")
    #expect(request.requiresMacReview)
  }

  @Test func exitPlanModeAllowEchoesTheInput() throws {
    let body = ##"{"session_id":"s","tool_name":"ExitPlanMode","tool_input":{"plan":"Plan\n1. Do it"}}"##
    let hook = try ClaudePermissionHook.parse(Data(body.utf8))
    let allow = try json(hook.responseBody(for: .allow))
    #expect(allow["hookSpecificOutput"]?["decision"]?["updatedInput"] == hook.toolInput)
  }

  @Test(arguments: [0, 1])
  func summaryEvidenceIsCompleteOnlyThroughTheLimit(extra: Int) {
    let description = String(repeating: "s", count: WireLimits.maxPreviewCharacters + extra)
    let hook = ClaudePermissionHook(sessionID: "s", cwd: nil, toolName: "Bash", toolInput: .object([
      "description": .string(description), "command": .string("ls"),
    ]))
    let request = hook.permissionRequest(id: "p", askedAt: askedAt)
    #expect(request.evidenceComplete == (extra == 0))
  }

  @Test(arguments: [0, 1])
  func aCompleteDetailAtTheLimitCanStillBeApproved(extra: Int) {
    let command = String(repeating: "c", count: WireLimits.maxTextCharacters + extra)
    let hook = ClaudePermissionHook(sessionID: "s", cwd: nil, toolName: "Bash", toolInput: .object([
      "description": .string("Run the command"), "command": .string(command),
    ]))
    #expect(hook.permissionRequest(id: "p", askedAt: askedAt).evidenceComplete == (extra == 0))
  }

  @Test func editOptionsAppearInTheApprovalEvidence() {
    let input = JSONValue.object([
      "file_path": .string("notes.txt"), "old_string": .string("one"), "new_string": .string("two"),
      "replace_all": .bool(true),
    ])
    let hook = ClaudePermissionHook(sessionID: "s", cwd: nil, toolName: "Edit", toolInput: input)
    let request = hook.permissionRequest(id: "p", askedAt: askedAt)
    #expect(request.evidenceComplete == true && request.detail == input.compactText)
  }

  @Test func rejectsOversizedMalformedAndOtherEvents() throws {
    #expect(throws: HookParseError.tooLarge) {
      try ClaudePermissionHook.parse(Data(count: HookLimits.maxBodyBytes + 1))
    }
    #expect(throws: HookParseError.malformed) { try ClaudePermissionHook.parse(Data("not json".utf8)) }
    #expect(throws: HookParseError.malformed) { try ClaudePermissionHook.parse(Data(#"{"session_id":""}"#.utf8)) }
    #expect(throws: HookParseError.wrongEvent) {
      try ClaudePermissionHook.parse(Data(#"{"session_id":"s","hook_event_name":"Stop","tool_name":"Bash"}"#.utf8))
    }
  }

  @Test func aMissingToolInputCannotStandInForAnExplicitNullArgument() throws {
    let omitted = Data(#"{"session_id":"s","tool_name":"custom"}"#.utf8)
    #expect(throws: HookParseError.malformed) { try ClaudePermissionHook.parse(omitted) }
    let empty = Data(#"{"session_id":"s","tool_name":"custom","tool_input":null}"#.utf8)
    #expect(try ClaudePermissionHook.parse(empty).toolInput == .null)
  }

  @Test func capsLongDetails() throws {
    let command = String(repeating: "x", count: WireLimits.maxTextCharacters * 2)
    let body = try JSONEncoder().encode(JSONValue.object([
      "session_id": .string("s"),
      "tool_name": .string("Bash"),
      "tool_input": .object(["command": .string(command)]),
    ]))
    let request = try ClaudePermissionHook.parse(body).permissionRequest(id: "p", askedAt: askedAt)
    #expect(request.detail.count == WireLimits.maxTextCharacters)
    #expect(request.summary.count <= WireLimits.maxPreviewCharacters)
    #expect(request.evidenceComplete == false)
  }

  @Test func eventsMapToStatusSignals() throws {
    let notification = try ClaudeHookEvent.parse(hookFixture("notification-permission-prompt"))
    #expect(notification.kind == .notification(type: "permission_prompt"))
    #expect(notification.state == .needsYou(reason: .permission))
    #expect(notification.clears == .none)

    let post = try ClaudeHookEvent.parse(hookFixture("post-tool-use"))
    #expect(post.state == .working)
    #expect(post.clears == .tool("Bash"))

    let stop = ClaudeHookEvent(sessionID: "s", cwd: nil, kind: .stop)
    #expect(stop.state == .idle)
    #expect(stop.clears == .all)
    #expect(ClaudeHookEvent(sessionID: "s", cwd: nil, kind: .stopFailure).state == .failed)
    #expect(ClaudeHookEvent(sessionID: "s", cwd: nil, kind: .sessionEnd).state == .done)
    #expect(ClaudeHookEvent(sessionID: "s", cwd: nil, kind: .other("PreCompact")).state == nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PermissionBrokerTests {
  func hook() throws -> ClaudePermissionHook {
    try ClaudePermissionHook.parse(hookFixture("permission-request-bash"))
  }

  @Test func holdsUntilResolved() async throws {
    let broker = PermissionBroker(timeout: .seconds(30))
    let hook = try hook()
    let holding = Task { await broker.hold(hook, zmxSession: "supa-1") }
    try await eventually { await !broker.held.isEmpty }
    let held = try #require(await broker.held.first)
    #expect(held.zmxSession == "supa-1")
    #expect(held.claudeSessionID == "abc123")
    try await broker.resolve(permissionID: held.request.id, decision: .allow)
    let outcome = await holding.value
    guard case let .decided(body) = outcome else {
      Issue.record("expected a decision, got \(outcome)")
      return
    }
    #expect(String(bytes: body, encoding: .utf8)?.contains(#""behavior":"allow""#) == true)
    #expect(await broker.held.isEmpty)
  }

  @Test func anInvalidCustomAnswerLeavesTheQuestionPending() async throws {
    let broker = PermissionBroker(timeout: .seconds(30))
    let question = try ClaudePermissionHook.parse(hookFixture("permission-request-ask-user-question"))
    let holding = Task { await broker.hold(question, zmxSession: nil) }
    try await eventually { await !broker.held.isEmpty }
    let held = try #require(await broker.held.first)
    for invalid in ["  ", String(repeating: "x", count: WireLimits.maxComposerCharacters + 1)] {
      await #expect(throws: WireError.self) {
        try await broker.resolve(permissionID: held.request.id, decision: .customAnswer(invalid))
      }
    }
    try await broker.resolve(permissionID: held.request.id, decision: .customAnswer("Something else"))
    #expect(await !(holding.value).responseBody.isEmpty)
  }

  @Test func timesOutWithNoDecision() async throws {
    let broker = PermissionBroker(timeout: .milliseconds(100))
    let start = ContinuousClock.now
    let outcome = try await broker.hold(hook(), zmxSession: nil)
    #expect(outcome == .timedOut)
    #expect(outcome.responseBody.isEmpty)
    #expect(ContinuousClock.now - start < .seconds(2))
  }

  @Test func answeringAtTheMacClearsTheHold() async throws {
    let broker = PermissionBroker(timeout: .seconds(30))
    let hook = try hook()
    let holding = Task { await broker.hold(hook, zmxSession: nil) }
    try await eventually { await !broker.held.isEmpty }
    await broker.clear(claudeSessionID: "abc123", scope: .tool("Edit"))
    #expect(await broker.held.count == 1)
    await broker.clear(claudeSessionID: "abc123", scope: .tool("Bash"))
    #expect(await holding.value == .cleared)
  }

  @Test func shutdownReleasesHoldsAndRefusesNewOnes() async throws {
    let broker = PermissionBroker(timeout: .seconds(30))
    let hook = try hook()
    let holding = Task { await broker.hold(hook, zmxSession: nil) }
    try await eventually { await !broker.held.isEmpty }
    await broker.shutdown()
    #expect(await holding.value == .shutDown)
    #expect(await broker.hold(hook, zmxSession: nil) == .shutDown)
  }
}
