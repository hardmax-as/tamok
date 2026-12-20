import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct GeminiTests {
  static let convA = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
  static let convB = "bbbbbbbb-cccc-4ddd-8eee-ffffffffffff"

  // MARK: - Interactive vs non-interactive detection

  @Test func recognizesInteractiveAgyAndExcludesOneShotSubcommands() {
    let interactive = [
      "agy",
      "/Users/example/.local/bin/agy",
      "agy --dangerously-skip-permissions",
      "agy --resume \(Self.convA)",
      "agy -r \(Self.convA)",
      "agy --conversation \(Self.convA)",
      "agy --continue",
      "agy -c",
      "agy --model gemini-4-neon-xhigh --effort xhigh --prompt-interactive Fix the --print and usage bug",
      "agy --add-dir /tmp/evidence -i check agy -p and agy usage and --resume \(Self.convB)",
    ]
    for command in interactive {
      #expect(AgentProcessFinder.agent(of: command) == .gemini, "Expected interactive: \(command)")
      #expect(GeminiParsers.isInteractive(command), "Expected interactive: \(command)")
    }

    let nonInteractive = [
      "agy -p \"hello\"", "agy --print \"hello\"", "agy --prompt \"hello\"", "agy --print=hello",
      "agy --prompt=hello", "agy usage", "agy --model gemini-4-neon-high usage", "agy models",
      "agy conversations list", "agy acp", "agy --help", "agy -h", "agy --version", "agy -v",
      "agy mcp list", "agy plugin list", "agy plugins", "agy update", "agy install",
      "agy agent", "agy agents", "agy remote-control status", "agy changelog",
    ]
    for command in nonInteractive {
      #expect(AgentProcessFinder.agent(of: command) == nil, "Expected excluded: \(command)")
      #expect(!GeminiParsers.isInteractive(command), "Expected excluded: \(command)")
    }
  }

  @Test func commandFlagsStopBeforePromptInteractiveText() {
    let flags = GeminiParsers.commandFlags(
      "agy --dangerously-skip-permissions --model gemini-4-neon-high --effort high "
        + "--resume \(Self.convA) --prompt-interactive Brief mentioning --print -p usage --resume \(Self.convB)"
    )
    #expect(flags.isInteractive)
    #expect(flags.resumedConversationID == Self.convA)
    #expect(flags.model == "gemini-4-neon-high")
    #expect(flags.effort == "high")

    let inline = GeminiParsers.commandFlags("agy --conversation=\(Self.convB) --model=gemini-4-hydrogen-low")
    #expect(inline.isInteractive)
    #expect(inline.resumedConversationID == Self.convB)
    #expect(inline.model == "gemini-4-hydrogen-low")
  }

  // MARK: - Open-file lsof parsing & conversation binding

  @Test func parsesPresenceLockWithPriorityOverBrainAndFallbackToDb() {
    let base = URL(filePath: "/Users/example/.gemini/antigravity-cli")
    let raw = [
      "p41001",
      "f16", "ar", "tDIR", "n\(base.path)/brain/\(Self.convB)",
      "f91", "au", "tREG", "n\(base.path)/presence/\(Self.convA).lock",
      "p41002",
      "f82", "au", "tREG", "n\(base.path)/conversations/\(Self.convB).db",
      "p41003",
      "f10", "ar", "tREG", "n/other/place/presence/\(Self.convA).lock",
    ].joined(separator: "\0") + "\0"

    let found = GeminiTerminalProcess.parseOpenConversationIDs(in: Data(raw.utf8), baseDirectory: base)
    #expect(found[41001] == [Self.convA])
    #expect(found[41002] == [Self.convB])
    #expect(found[41003] == nil)
  }

  @Test func bindingPrefersOpenLockAndExplicitFlags() throws {
    let now = Date()
    let started = now.addingTimeInterval(-30)
    let parsedMeta = try GeminiParsers.metadata(Fixture.data("real/gemini/conversation_metadata.json"))
    let firstMeta = try #require(parsedMeta[Self.convA])
    #expect(firstMeta.title == "Fix parser timeout")
    #expect(firstMeta.workspacePaths.contains("/Users/example/dev/app"))

    let proc1 = GeminiProcess(pid: 101, cwd: "/Users/example/dev/app", startedAt: started)
    let proc2 = GeminiProcess(pid: 102, cwd: "/Users/example/dev/app", startedAt: started)
    let byLock = GeminiBinding.match(
      processes: [proc1, proc2],
      openIDs: [101: [Self.convA], 102: [Self.convB]],
      metadata: parsedMeta,
      lastConversations: ["/Users/example/dev/app": Self.convA],
      transcriptModified: { _ in now }
    )
    #expect(byLock == [101: Self.convA, 102: Self.convB])

    let resumed = GeminiProcess(
      pid: 201, cwd: "/Users/example/other", startedAt: started, resumedConversationID: Self.convA
    )
    let byFlag = GeminiBinding.match(
      processes: [resumed], openIDs: [:], metadata: [:], lastConversations: [:], transcriptModified: { _ in nil }
    )
    #expect(byFlag == [201: Self.convA])

    let duplicate = GeminiProcess(
      pid: 202, cwd: "/Users/example/other-2", startedAt: started, resumedConversationID: Self.convA
    )
    let contested = GeminiBinding.match(
      processes: [resumed, duplicate], openIDs: [:], metadata: [:],
      lastConversations: ["/Users/example/other": Self.convA], transcriptModified: { _ in now }
    )
    #expect(contested.isEmpty)
  }

  @Test func bindingMatchesUniqueCwdAndRefusesAmbiguousMultiTab() {
    let now = Date()
    let started = now.addingTimeInterval(-30)
    let proc1 = GeminiProcess(pid: 101, cwd: "/Users/example/dev/app", startedAt: started)
    let proc2 = GeminiProcess(pid: 102, cwd: "/Users/example/dev/app", startedAt: started)
    let metaRecent = [
      Self.convA: GeminiParsers.ConversationMeta(
        id: Self.convA,
        title: "Fix parser timeout",
        preview: "Done",
        updatedAt: now,
        workspacePaths: ["/Users/example/dev/app", "/Users/example/.spawn-agent/briefs/x/evidence"],
        isInternal: false
      ),
    ]
    let byCwd = GeminiBinding.match(
      processes: [proc1], openIDs: [:], metadata: metaRecent, lastConversations: [:], transcriptModified: { _ in now }
    )
    #expect(byCwd == [101: Self.convA])

    // Two unbound live agy processes sharing the same cwd MUST NOT guess or cross-attribute.
    let ambiguous = GeminiBinding.match(
      processes: [proc1, proc2], openIDs: [:], metadata: metaRecent,
      lastConversations: ["/Users/example/dev/app": Self.convA], transcriptModified: { _ in now }
    )
    #expect(ambiguous.isEmpty)
  }

  // MARK: - Transcript parsing, status, model & untrusted-input safety

  @Test func parsesRealScrubbedTranscriptToolResultsAndModel() throws {
    let data = try Fixture.data("real/gemini/transcript.jsonl")
    let entries = GeminiParsers.transcript(data, limit: 20)
    #expect(entries.map(\.role) == [.user, .tool, .tool, .tool, .assistant])
    #expect(entries[0].text == "Run the unit tests and fix the timeout in parser.swift.")
    #expect(entries[1].toolName == "read_file")
    #expect(entries[1].toolFilePaths == ["/Users/example/dev/app/Sources/Parser.swift"])
    #expect(entries[1].toolResult?.failed == false)
    #expect(entries[1].toolResult?.output?.contains("struct Parser") == true)
    #expect(entries[1].toolResult?.output?.contains("Created At:") == false)

    #expect(entries[2].toolName == "run_command")
    #expect(entries[2].text == "swift test --filter ParserTests")
    #expect(entries[2].toolResult?.failed == true)
    #expect(entries[2].toolResult?.output?.contains("timeout") == true)

    #expect(entries[3].toolName == "edit_file")
    #expect(entries[3].toolResult?.failed == false)
    #expect(entries[4].text == "Updated the parser timeout to 5 seconds and verified the fix.")

    let status = GeminiParsers.turnStatus(data)
    #expect(status.state == .idle && status.lastEventAt != nil)

    let model = try #require(GeminiParsers.sessionModel(data))
    #expect(model.name == "gemini-4-neon" && model.effort == "xhigh" && model.observedAt != nil)

    let activity = GeminiParsers.tailActivity(data)
    #expect(activity.lastActivityAt != nil)
    #expect(activity.activityLine == "Updated the parser timeout to 5 seconds and verified the fix.")
  }

  @Test func turnStatusDistinguishesWorkingQuestionFailedAndIdle() {
    let userOnly = Data(JSONTest.line([
      "step_index": 0, "type": "USER_INPUT", "status": "DONE",
      "created_at": "2026-12-08T09:00:00Z", "content": "Hi",
    ]).utf8)
    #expect(GeminiParsers.turnStatus(userOnly).state == .working)

    let runningTool = Data(JSONTest.line([
      "step_index": 1, "type": "PLANNER_RESPONSE", "status": "DONE",
      "created_at": "2026-12-08T09:00:01Z", "model": "gemini-4-neon-high",
      "tool_calls": [["name": "run_command", "args": ["CommandLine": "swift test"]]],
    ]).utf8)
    #expect(GeminiParsers.turnStatus(runningTool).state == .working)
    #expect(GeminiParsers.tailActivity(runningTool).activityLine == "$ swift test")

    let askingUser = Data(JSONTest.line([
      "step_index": 1, "type": "PLANNER_RESPONSE", "status": "DONE",
      "created_at": "2026-12-08T09:00:02Z", "model": "gemini-4-neon-high",
      "tool_calls": [["name": "ask_question", "args": ["questions": []]]],
    ]).utf8)
    #expect(GeminiParsers.turnStatus(askingUser).state == .needsYou(reason: .question))

    let failedTurn = Data(JSONTest.line([
      "step_index": 1, "type": "PLANNER_RESPONSE", "status": "ERROR",
      "created_at": "2026-12-08T09:00:03Z", "model": "gemini-4-neon-high",
    ]).utf8)
    #expect(GeminiParsers.turnStatus(failedTurn).state == .failed)

    let cancelledTurn = Data(JSONTest.line([
      "step_index": 1, "type": "PLANNER_RESPONSE", "status": "CANCELLED",
      "created_at": "2026-12-08T09:00:04Z", "model": "gemini-4-neon-high",
    ]).utf8)
    #expect(GeminiParsers.turnStatus(cancelledTurn).state == .idle)
  }

  @Test func genericStepStatusMapsCancelledToIdleAndWaitingToPermission() {
    for status in ["CANCELLED", "CANCELED"] {
      let interrupted = Data([
        JSONTest.line([
          "step_index": 0, "type": "USER_INPUT", "status": "DONE",
          "created_at": "2026-12-08T09:00:00Z", "content": "Run tests",
        ]),
        JSONTest.line([
          "step_index": 1, "type": "GENERIC", "status": status,
          "created_at": "2026-12-08T09:00:05Z", "content": "Interrupted",
        ]),
      ].joined(separator: "\n").utf8)
      #expect(GeminiParsers.turnStatus(interrupted).state == .idle)
    }

    let waiting = Data(JSONTest.line([
      "step_index": 1, "type": "GENERIC", "status": "WAITING",
      "created_at": "2026-12-08T09:00:06Z", "content": "Awaiting approval",
    ]).utf8)
    #expect(GeminiParsers.turnStatus(waiting).state == .needsYou(reason: .permission))

    let running = Data(JSONTest.line([
      "step_index": 1, "type": "GENERIC", "status": "RUNNING",
      "created_at": "2026-12-08T09:00:07Z", "content": "Running",
    ]).utf8)
    #expect(GeminiParsers.turnStatus(running).state == .working)
  }

  @Test func malformedAndOversizedTranscriptLinesAreSkippedSafely() {
    let huge = String(repeating: "x", count: 2 * 1024 * 1024 + 1024)
    let longText = String(repeating: "a", count: WireLimits.maxTextCharacters + 500)
    let payload = [
      "{not valid json",
      JSONTest.line(["step_index": 0, "type": "USER_INPUT", "content": huge]),
      JSONTest.line([
        "step_index": 1, "type": "USER_INPUT", "status": "DONE",
        "created_at": "2026-12-08T09:00:00Z", "content": longText,
      ]),
      JSONTest.line([
        "step_index": 2, "type": "PLANNER_RESPONSE", "status": "DONE",
        "model": "gemini-pro-orchestrator-neon", "content": "Done",
      ]),
    ].joined(separator: "\n")
    let data = Data(payload.utf8)
    let entries = GeminiParsers.transcript(data, limit: 10)
    #expect(entries.count == 2)
    #expect(entries[0].text.count == WireLimits.maxTextCharacters)
    #expect(entries[1].text == "Done")

    let model = GeminiParsers.sessionModel(data)
    #expect(model?.name == "gemini-pro-orchestrator-neon")
    #expect(model?.effort == nil)
  }

  @Test func screenActivityAndPushDisplayNameRecognizeGemini() {
    let workingScreen = """
    ● Ran 2 commands
    ⣻  Running command...
    └ Tip: Use /cs to search in your codebase.
    ────────────────────────────────────────
    > Auto mode (shift+tab to cycle)
    ────────────────────────────────────────
    esc to cancel      auto · Gemini 4 Neon · xhigh
    """
    #expect(ScreenActivity.geminiWorkingLine(workingScreen) == "Running command...")

    let idleScreenWithBrailleInPrompt = """
    ● Updated parser.swift
    ────────────────────────────────────────
    > ⣻  Typed inside prompt...
    ────────────────────────────────────────
    auto · Gemini 4 Neon · xhigh
    """
    #expect(ScreenActivity.geminiWorkingLine(idleScreenWithBrailleInPrompt) == nil)

    #expect(PushPayload.agentDisplayName("gemini") == "Gemini")
    #expect(PushPayload.agentDisplayName("antigravity") == "Gemini")
    #expect(PushPayload.agentDisplayName("agy") == "Gemini")
    #expect(RelayPushContent.relayAgent("gemini") == "agent")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct GeminiBindingTests {
  private static let convA = GeminiTests.convA
  private static let convB = GeminiTests.convB

  @Test func parsesConversationDBWithPriorityOverPresenceLockAndBrain() {
    let base = URL(filePath: "/Users/example/.gemini/antigravity-cli")
    let raw = [
      "p42001",
      "f14", "au", "tREG", "n\(base.path)/conversations/\(Self.convA).db",
      "f22", "ar", "tREG", "n\(base.path)/brain/\(Self.convB)/.system_generated/logs/transcript.jsonl",
      "p42002",
      "f14", "au", "tREG", "n\(base.path)/conversations/\(Self.convA).db",
      "f91", "au", "tREG", "n\(base.path)/presence/\(Self.convB).lock",
      "p42003",
      "f14", "ar", "tREG", "n\(base.path)/conversations/\(Self.convA).db",
      "f22", "ar", "tREG", "n\(base.path)/brain/\(Self.convB)/.system_generated/logs/transcript.jsonl",
      "p42004",
      "f22", "ar", "tREG", "n\(base.path)/brain/\(Self.convA)/notes.md",
    ].joined(separator: "\0") + "\0"

    let found = GeminiTerminalProcess.parseOpenConversationIDs(in: Data(raw.utf8), baseDirectory: base)
    #expect(found[42001] == [Self.convA])
    #expect(found[42002] == [Self.convA])
    #expect(found[42003] == [Self.convB])
    #expect(found[42004] == [Self.convA])
  }

  @Test func bindingAllowsSharedKernelVerifiedConversation() async throws {
    let now = Date()
    let started = now.addingTimeInterval(-30)
    let cwd = "/Users/example/dev/app"
    let base = URL(filePath: "/Users/example/.gemini/antigravity-cli")
    let lsof = [
      "p101", "f91", "au", "tREG", "n\(base.path)/presence/\(Self.convA).lock",
      "p102", "f14", "au", "tREG", "n\(base.path)/conversations/\(Self.convA).db",
      "f22", "ar", "tREG", "n\(base.path)/brain/\(Self.convB)/.system_generated/logs/transcript.jsonl",
    ].joined(separator: "\0") + "\0"
    let openIDs = GeminiTerminalProcess.parseOpenConversationIDs(in: Data(lsof.utf8), baseDirectory: base)
    #expect(openIDs == [101: [Self.convA], 102: [Self.convA]])

    let procLock = GeminiProcess(pid: 101, cwd: cwd, startedAt: started, resumedConversationID: Self.convA)
    let procDB = GeminiProcess(pid: 102, cwd: cwd, startedAt: started, resumedConversationID: Self.convA)
    let procUnbound = GeminiProcess(pid: 103, cwd: cwd, startedAt: started)
    let meta = [Self.convA: GeminiParsers.ConversationMeta(
      id: Self.convA, title: "Shared", preview: "Ready", updatedAt: now, workspacePaths: [cwd], isInternal: false
    )]
    let matched = GeminiBinding.match(
      processes: [procLock, procDB, procUnbound], openIDs: openIDs,
      metadata: meta, lastConversations: [cwd: Self.convA], transcriptModified: { _ in now }
    )
    #expect(matched == [101: Self.convA, 102: Self.convA])

    let temp = try TempDirectory()
    defer { temp.cleanup() }
    _ = try temp.write(
      "antigravity-cli/brain/\(Self.convA)/.system_generated/logs/transcript.jsonl",
      Fixture.text("real/gemini/transcript.jsonl")
    )
    let enricher = GeminiEnricher(configuration: .init(baseDirectory: temp.url.appending(path: "antigravity-cli")))
    let enriched = await enricher.enrich(processes: [procLock, procDB], openIDs: openIDs)
    for pid in [Int32(101), Int32(102)] {
      let item = try #require(enriched[pid])
      #expect(item.agentSessionID == Self.convA && item.state == .idle && item.statusSource == .stateFile)
      #expect(item.transcriptPath != nil)
    }
  }

  @Test func bindingKeepsFlagOnlyAndUnboundCwdClaimsExclusive() {
    let now = Date()
    let started = now.addingTimeInterval(-30)
    let cwd = "/Users/example/dev/app"
    let meta = [Self.convA: GeminiParsers.ConversationMeta(
      id: Self.convA, title: "Shared", preview: "Ready", updatedAt: now, workspacePaths: [cwd], isInternal: false
    )]
    let procLock = GeminiProcess(pid: 101, cwd: cwd, startedAt: started, resumedConversationID: Self.convA)
    let flagA = GeminiProcess(pid: 201, cwd: "/tmp/a", startedAt: started, resumedConversationID: Self.convA)
    let flagB = GeminiProcess(pid: 202, cwd: "/tmp/b", startedAt: started, resumedConversationID: Self.convA)
    #expect(GeminiBinding.match(
      processes: [procLock, flagA], openIDs: [101: [Self.convA]],
      metadata: meta, lastConversations: [cwd: Self.convA], transcriptModified: { _ in now }
    ) == [101: Self.convA])
    #expect(GeminiBinding.match(
      processes: [flagA, flagB], openIDs: [:],
      metadata: meta, lastConversations: ["/tmp/a": Self.convA], transcriptModified: { _ in now }
    ).isEmpty)
    let unbound = [
      GeminiProcess(pid: 103, cwd: cwd, startedAt: started),
      GeminiProcess(pid: 104, cwd: cwd, startedAt: started),
    ]
    #expect(GeminiBinding.match(
      processes: unbound, openIDs: [:],
      metadata: meta, lastConversations: [cwd: Self.convA], transcriptModified: { _ in now }
    ).isEmpty)
  }
}
