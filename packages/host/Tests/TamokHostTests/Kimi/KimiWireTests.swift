import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct KimiWireTests {
  /// Every field Tamok reads, by record. This fails loudly when a refreshed fixture no longer has one
  /// (Fixtures/synthetic/kimi/README.md says where each comes from).
  @Test func theFixturesHaveEveryFieldTamokReads() throws {
    let lines = try Fixture.lines("synthetic/kimi/wire.jsonl")
    func value(_ path: String, in object: [String: Any]) -> Any? {
      path.split(separator: ".").reduce(object as Any?) { ($0 as? [String: Any])?[String($1)] }
    }
    let records: [([String?], [String])] = [
      (["metadata", nil], ["protocol_version", "min_protocol_version"]),
      (["turn.prompt", nil], ["input", "origin.kind", "promptId", "trigger", "time"]),
      (["turn.ended", nil], ["reason", "durationMs", "time"]),
      (["context.append_message", nil], ["message.role", "message.content", "message.origin.kind", "time"]),
      (["context.append_loop_event", "step.begin"], ["time"]),
      (["context.append_loop_event", "content.part"], ["event.uuid", "event.part.type"]),
      (["context.append_loop_event", "tool.call"], ["event.uuid", "event.toolCallId", "event.name", "event.args"]),
      (["context.append_loop_event", "tool.result"], ["event.toolCallId", "event.result.output"]),
      (["interaction.request", nil], ["id", "kind"]),
      (["interaction.resolved", nil], ["id"]),
      (["llm.request", nil], ["kind", "model", "modelAlias", "thinkingEffort"]),
      (["profile.bind", nil], ["modelAlias", "thinkingEffort"]),
    ]
    for (kind, fields) in records {
      let (type, event) = (kind[0] ?? "", kind[1])
      let matching = lines.filter {
        $0["type"] as? String == type && (event == nil || value("event.type", in: $0) as? String == event)
      }
      #expect(!matching.isEmpty, "no \(type) \(event ?? "")")
      for field in fields {
        #expect(matching.allSatisfy { value(field, in: $0) != nil }, "\(type) \(event ?? "") lost \(field)")
      }
    }
    let state = try #require(JSONTest.object(Fixture.data("synthetic/kimi/state.json")))
    #expect(state["id"] is String && state["title"] is String && state["cwd"] is String)
    #expect(try KimiStore.lock(Fixture.data("synthetic/kimi/session.lock"), session: KimiWorld.session)?.pid == 4242)
    for field in ["version", "token", "pid", "hostname", "startedAt", "clientIdentity"] {
      var lock = try #require(JSONTest.object(Fixture.data("synthetic/kimi/session.lock")))
      lock[field] = nil
      #expect(KimiStore.lock(JSONTest.data(lock), session: KimiWorld.session) == nil, "a lock without \(field)")
    }
  }

  @Test func chatShowsWhatTheUserAndKimiSaid() throws {
    let entries = try KimiWire.transcript(Fixture.data("synthetic/kimi/wire.jsonl"), limit: 50)
    #expect(entries.map(\.role) == [.user, .assistant, .tool, .tool, .assistant])
    #expect(entries.map(\.text) == [
      "Why does the login test fail?", "I'll run the test first.", "pnpm test login", "src/login.ts",
      "The redirect is missing. **Fixed** in `src/login.ts`.",
    ])
    #expect(entries[2].toolName == "Bash" && entries[2].toolResult?.failed == true)
    #expect(entries[2].toolResult?.output == "1 failed: expected 302, got 200")
    #expect(entries[3].toolFilePaths == ["src/login.ts"] && entries[3].toolResult?.failed == false)
    #expect(entries[3].toolResult?.output == "export function login() {}")
    #expect(entries[4].turnDurationMs == 18000)
    #expect(Set(entries.map(\.id)).count == entries.count)
    #expect(try KimiWire.transcript(Fixture.data("synthetic/kimi/wire.jsonl"), limit: 2).map(\.id)
      == entries.suffix(2).map(\.id))
  }

  /// A tail starts in the middle of the file; ids must not depend on where.
  @Test func idsSurviveAGrowingFile() throws {
    let data = try Fixture.data("synthetic/kimi/wire.jsonl")
    let all = KimiWire.transcript(data, limit: 50)
    let cut = try #require(data.firstIndex(of: 10)) + 1
    let tail = KimiWire.transcript(data.subdata(in: cut ..< data.count), startingAt: UInt64(cut), limit: 50)
    #expect(tail == all)
  }

  private func chat(_ records: [[String: Any]]) -> [TranscriptEntry] {
    KimiWire.transcript(Data(records.map(JSONTest.line).joined(separator: "\n").utf8), limit: 50)
  }

  private func turn(_ text: String, origin: [String: Any] = ["kind": "user"]) -> [[String: Any]] {
    let content = [["type": "text", "text": text]]
    return [
      ["type": "turn.prompt", "input": content, "origin": origin, "promptId": "p", "trigger": "normal"],
      ["type": "context.append_message", "message": ["role": "user", "content": content, "origin": origin]],
    ]
  }

  private func say(_ text: String) -> [[String: Any]] {
    [["type": "context.append_loop_event", "event": ["type": "content.part", "part": ["type": "text", "text": text]]]]
  }

  @Test func undoClearAndCompactionFollowTheTerminal() {
    let two = turn("one") + say("first") + turn("two") + say("second")
    #expect(chat(two + [["type": "context.undo", "count": 1]]).map(\.text) == ["one", "first"])
    #expect(chat(two + [["type": "context.undo", "count": 1]] + turn("three")).map(\.text) == ["one", "first", "three"])
    #expect(chat(two + [["type": "context.undo", "count": 5]]).isEmpty, "the undone turn started before this slice")
    #expect(chat(two + [["type": "context.clear"]] + turn("new")).map(\.text) == ["new"])
    let compacted = chat(two + [["type": "context.apply_compaction", "summary": "Summary", "compactedCount": 4]]
      + turn("three") + [["type": "context.undo", "count": 1]])
    #expect(compacted.map(\.text) == ["one", "first", "two", "second", "Summary"])
    #expect(compacted.last?.role == .system && compacted.last?.kind == .compactionSummary)
  }

  @Test func onlyTheUsersOwnWordsLookLikeTheirs() {
    for kind in ["injection", "system_trigger", "task", "cron_job", "cron_missed", "hook_result", "retry"] {
      #expect(chat(turn("hidden", origin: ["kind": kind])).isEmpty, "\(kind)")
    }
    let skill: [String: Any] = [
      "kind": "skill_activation", "trigger": "user-slash", "skillName": "review", "skillArgs": "src",
    ]
    #expect(chat(turn("the whole skill text", origin: skill)).map(\.text) == ["/review src"])
    let plugin: [String: Any] = ["kind": "plugin_command", "pluginId": "acme", "commandName": "ship"]
    #expect(chat(turn("the whole command text", origin: plugin)).map(\.text) == ["/acme:ship"])
    let named: [String: Any] = [
      "role": "user",
      "origin": ["kind": "user", "skillActivations": [["skillName": "x"]]],
      "content": [
        ["type": "text", "text": "skill"],
        ["type": "text", "text": "typed"],
        ["type": "image_url", "imageUrl": ["url": "data:"]],
      ],
    ]
    #expect(chat([["type": "context.append_message", "message": named]]).map(\.text) == ["typed\n[image]"])
  }

  @Test func aShellCommandIsOneToolEntry() {
    func shell(_ text: String, _ origin: [String: Any]) -> [String: Any] {
      ["type": "context.append_message", "message": [
        "role": "user", "content": [["type": "text", "text": text]],
        "origin": origin.merging(["kind": "shell_command"]) { $1 },
      ]]
    }
    let entries = chat([
      shell("<bash-input>\necho &lt;a&gt; &amp;&amp; false\n</bash-input>", ["phase": "input"]),
      shell("<bash-stdout>&lt;a&gt;</bash-stdout><bash-stderr>no</bash-stderr>", ["phase": "output", "isError": true]),
    ])
    #expect(entries.map(\.text) == ["echo <a> && false"] && entries.first?.toolName == "Bash")
    #expect(entries.first?.toolResult?.output == "<a>\nno" && entries.first?.toolResult?.failed == true)
  }

  @Test func hostileRecordsAreCappedOrSkipped() {
    let long = String(repeating: "x", count: 100_000)
    #expect(chat(say(long)).first.map { $0.text.count <= WireLimits.maxTextCharacters } == true)
    #expect(chat([
      ["type": "context.append_loop_event", "event": "nope"], ["type": "context.append_message", "message": 1],
      ["type": "context.undo", "count": -3], ["type": "context.undo"], ["type": "context.apply_compaction"],
      ["type": "turn.ended", "reason": "completed", "durationMs": 1], ["type": "future.record"],
      [
        "type": "context.append_loop_event",
        "event": ["type": "tool.result", "toolCallId": "x", "result": ["output": 1]],
      ],
    ]).isEmpty)
    #expect(KimiWire.status(Data("{\n[]\n1".utf8)) == KimiWire.Status())
  }
}

/// Typing must never reach one of Kimi's own prompts, and its approvals are answered in the live terminal.
@Suite(.timeLimit(.minutes(5)))
struct KimiPromptTests {
  @Test(arguments: ["approval-panel", "question-dialog"])
  func anOpenPromptRefusesTypedText(name: String) throws {
    let screen = try Fixture.text("synthetic/kimi/\(name).txt")
    #expect(throws: WireError.self) { try TerminalInputCheck.requireClear(screen, agent: "kimi") }
    // A phone-sized terminal cuts the hint.
    let narrow = screen.split(separator: "\n", omittingEmptySubsequences: false).map { $0.prefix(32) }
    #expect(throws: WireError.self) {
      try TerminalInputCheck.requireClear(narrow.joined(separator: "\n"), agent: "kimi")
    }
    #expect(throws: Never.self) { try TerminalInputCheck.requireClear("● Done.\n\n> \n\n  k3 · ~/shop", agent: "kimi") }
  }

  /// Hint lines of the other pickers in `tui/components/dialogs` at the commit in the fixtures' README.
  @Test(arguments: [
    "↑↓ navigate · ←→ page · Enter select · Esc cancel", "Tab toggle provider · ↑↓ navigate · Enter select",
    "Enter to submit  ·  Esc to cancel", "Tab / ↑↓ to switch  ·  Enter for next field  ·  Esc to cancel",
    "←→ switch · Enter select · Esc cancel", "↑↓ navigate · Space toggle · Enter apply · Esc cancel",
    "Shift-Enter/Ctrl-J newline · Esc cancel", "↑↓ reorder · Space done · E edit · D delete · Esc cancel",
    " Tab switch · Enter install · Esc cancel", "↑↓ navigate · D delete · Esc cancel",
    "↑↓ navigate · Enter select · Esc stay · Ctrl+C keep and exit", "Tab next field · Enter create · Esc cancel",
    "↑↓ navigate · Enter open · Ctrl+N new · Ctrl+X delete · Esc cancel",
    "Enlarge terminal to review sources. Esc exit.",
  ])
  func anOpenPickerRefusesTypedText(hint: String) {
    #expect(throws: WireError.self) { try TerminalInputCheck.requireClear("Pick one\n\n  \(hint)\n────", agent: "kimi")
    }
    // The same words in another agent's answer, or further up in Kimi's own, are just text.
    #expect(throws: Never.self) { try TerminalInputCheck.requireClear("It says \(hint)\n\n> ", agent: "claude") }
    let answer = "It says \(hint)" + String(repeating: "\nmore text", count: 9)
    #expect(throws: Never.self) { try TerminalInputCheck.requireClear(answer, agent: "kimi") }
  }

  /// Through the check every phone write passes: the session's own agent decides.
  @Test(arguments: ["kimi", "claude"])
  func theSessionsAgentDecidesWhichPanelsBlock(agent: String) async throws {
    let source = FixtureSource()
    let registry = SessionRegistry()
    let row = SessionSummary(
      id: "fixture:pane", title: "Pane", agent: agent, source: source.id, cwd: "/work", state: .idle,
      statusSource: .stateFile, updatedAt: Date(), capabilities: [.readScreen, .sendText, .sendKeys]
    )
    try await source.add(row, screen: Fixture.text("synthetic/kimi/question-dialog.txt"))
    await registry.register(source)
    await registry.refreshAll()
    let check = TerminalInputCheck(registry: registry, session: row.id)
    if agent == "kimi" {
      await #expect(throws: WireError.self) { try await check.check(adapterReadsScreen: false) }
    } else {
      try await check.check(adapterReadsScreen: false)
    }
  }

  @Test func aWorkingAgentsHintIsNotAPicker() {
    for line in [
      "✦ Thinking… (esc to cancel, 12s)",
      "• Working (3s • esc to interrupt)",
      "↑ to edit · ctrl-s to steer",
    ] {
      #expect(throws: Never.self) { try TerminalInputCheck.requireClear(line, agent: "kimi") }
    }
  }

  @Test func anApprovalNeedsTheLiveTerminal() throws {
    let dialog = try #require(ScreenDialog.parse(Fixture.text("synthetic/kimi/approval-panel.txt")))
    #expect(dialog.choices == ["Approve once", "Approve for this session", "Reject", "Reject with feedback"])
    #expect(dialog.refusalChoice == nil && dialog.completeDetail == nil)
    for choice in dialog.choices {
      #expect(throws: WireError.self) { try dialog.key(for: .answer(choice)) }
    }
    #expect(try dialog.key(for: .answer("Approve once"), reviewedLiveTerminal: true) == "1")
    // A standing approval stays on the Mac even then.
    #expect(throws: WireError.self) {
      try dialog.key(for: .answer("Approve for this session"), reviewedLiveTerminal: true)
    }
  }
}
