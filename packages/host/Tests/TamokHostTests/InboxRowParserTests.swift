import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Last activity (TAM-39) and the live activity line (TAM-16) from transcripts and screens.
@Suite(.timeLimit(.minutes(5)))
struct LastActivityTests {
  /// A real idle Claude transcript tail (scrubbed): after the last assistant message come a stop-hook
  /// summary, a turn duration, an `away_summary` three minutes later and a `queue-operation` 1 h 41 min
  /// later, plus metadata lines without timestamps. Only the assistant message counts.
  @Test func claudeLastActivityIsTheLastUserOrAssistantLine() throws {
    let data = try Fixture.data("real/claude/idle-tail.jsonl")
    let activity = ClaudeParsers.tailActivity(data)
    #expect(activity.lastActivityAt == ISODate.parse("2026-11-24T11:07:27.152Z"))
    // Not vacuous: the fixture has later timestamped lines that a naive reader would pick.
    let stamps = JSONLines.objects(data).compactMap { ISODate.parse($0["timestamp"]) }
    let latest = try #require(stamps.max())
    #expect(latest > (activity.lastActivityAt ?? .distantFuture))
    let away = JSONLines.objects(data).first { $0["subtype"] as? String == "away_summary" }
    #expect(ISODate.parse(away?["timestamp"]) ?? .distantPast > (activity.lastActivityAt ?? .distantFuture))
  }

  @Test func claudeLastActivitySkipsMetaLines() {
    let lines = [
      JSONTest.claudeLine("assistant", "a1", content: "Done.", extra: ["timestamp": "2026-11-27T21:17:00.000Z"]),
      JSONTest.claudeLine(
        "user", "m1", content: "<command-name>/usage</command-name>",
        extra: ["timestamp": "2026-11-28T06:31:00.000Z", "isMeta": true]
      ),
      JSONTest.line(["type": "system", "subtype": "away_summary", "timestamp": "2026-11-28T06:32:00.000Z"]),
      JSONTest.line(["type": "permission-mode", "permissionMode": "auto"]),
    ]
    let activity = ClaudeParsers.tailActivity(Data(lines.joined(separator: "\n").utf8))
    #expect(activity.lastActivityAt == ISODate.parse("2026-11-27T21:17:00.000Z"))
  }

  /// A tool result is the agent working: it counts as activity.
  @Test func claudeToolResultsCountAsActivity() {
    let lines = [
      JSONTest.claudeLine(
        "assistant", "a1",
        content: [["type": "tool_use", "name": "Bash", "input": ["command": "pnpm test"]]],
        extra: ["timestamp": "2026-11-28T08:00:00.000Z"]
      ),
      JSONTest.claudeLine(
        "user", "u1", content: [["type": "tool_result", "content": "ok"]],
        extra: ["timestamp": "2026-11-28T08:00:09.000Z"]
      ),
    ]
    let activity = ClaudeParsers.tailActivity(Data(lines.joined(separator: "\n").utf8))
    #expect(activity.lastActivityAt == ISODate.parse("2026-11-28T08:00:09.000Z"))
    #expect(activity.activityLine == "$ pnpm test")
  }

  @Test func claudeActivityLineFromTheLastAssistantText() {
    let lines = [
      JSONTest.claudeLine(
        "assistant", "a1",
        content: [["type": "text", "text": "\n**Found it.** See [the docs](https://x.example)\nmore"]],
        extra: ["timestamp": "2026-11-28T08:00:00.000Z"]
      ),
    ]
    let activity = ClaudeParsers.tailActivity(Data(lines.joined(separator: "\n").utf8))
    #expect(activity.activityLine == "Found it. See the docs")
  }

  /// A fresh prompt with no answer yet: no transcript line (the screen fallback takes over).
  @Test func claudeNoActivityLineRightAfterAPrompt() {
    let lines = [
      JSONTest.claudeLine("assistant", "a1", content: "Earlier answer", extra: ["timestamp": "2026-11-28T07:00:00Z"]),
      JSONTest.claudeLine("user", "u1", content: "Next task", extra: ["timestamp": "2026-11-28T08:00:00Z"]),
    ]
    let activity = ClaudeParsers.tailActivity(Data(lines.joined(separator: "\n").utf8))
    #expect(activity.lastActivityAt == ISODate.parse("2026-11-28T08:00:00Z"))
    #expect(activity.activityLine == nil)
  }

  @Test func codexLastActivityIsTheLastLineWithATimestamp() throws {
    let data = try Fixture.data("real/codex/rollout.jsonl")
    let stamps = JSONLines.objects(data).compactMap { ISODate.parse($0["timestamp"]) }
    let activity = CodexParsers.tailActivity(data)
    #expect(activity.lastActivityAt == stamps.last)
    #expect(activity.lastActivityAt != nil)
  }

  @Test func codexActivityLineFromTheLastToolCall() {
    let lines = [
      JSONTest.line(["type": "response_item", "timestamp": "2026-11-28T08:00:00Z", "payload": [
        "type": "function_call", "name": "exec_command", "arguments": #"{"cmd":"swift test"}"#,
      ]]),
      JSONTest.line(["type": "event_msg", "timestamp": "2026-11-28T08:00:05Z", "payload": ["type": "token_count"]]),
    ]
    let activity = CodexParsers.tailActivity(Data(lines.joined(separator: "\n").utf8))
    #expect(activity.activityLine == "$ swift test")
    #expect(activity.lastActivityAt == ISODate.parse("2026-11-28T08:00:05Z"))
  }

  @Test func toolLines() {
    #expect(ActivityLine.tool(name: "Bash", summary: "pnpm test") == "$ pnpm test")
    #expect(ActivityLine.tool(name: "exec_command", summary: "ls -la") == "$ ls -la")
    #expect(ActivityLine.tool(name: "Read", summary: "/Users/example/Sources/Parser.swift") == "Reading Parser.swift")
    #expect(ActivityLine.tool(name: "Edit", summary: "/a/b/c.ts") == "Editing c.ts")
    #expect(ActivityLine.tool(name: "Write", summary: "/a/b/new.md") == "Editing new.md")
    #expect(ActivityLine.tool(name: "Grep", summary: "returnTo") == "Searching returnTo")
    #expect(ActivityLine.tool(name: "WebFetch", summary: "https://x.example") == "Web · https://x.example")
    #expect(ActivityLine.tool(name: "Task", summary: "Find the bug") == "Subagent · Find the bug")
    #expect(ActivityLine.tool(name: "Skill", summary: "ship") == "/ship")
    #expect(ActivityLine.tool(name: "mcp__linear__save_issue", summary: "") == "linear · save_issue")
    #expect(ActivityLine.tool(name: "TodoWrite", summary: "") == "TodoWrite")
    let long = ActivityLine.tool(name: "Bash", summary: String(repeating: "x", count: 500))
    #expect(long.count == WireLimits.maxActivityCharacters)
    #expect(long.hasSuffix("…"))
  }

  @Test func screenStatusLineFromARealClaudeScreen() throws {
    let working = try Fixture.text("real/screens/claude-working.txt")
    #expect(ScreenActivity.statusLine(working) == "Tinkering… · 1s · thinking with high effort")
    // "✻ Churned for 13s · done 9:30 AM" is the finished turn, not a live status.
    #expect(try ScreenActivity.statusLine(Fixture.text("real/screens/claude-idle.txt")) == nil)
  }

  @Test func screenStatusLineFromCodex() throws {
    let working = try Fixture.text("synthetic/screens/codex-working.txt")
    #expect(ScreenActivity.statusLine(working) == "Working · 3h 38m 30s · 4 background terminals running")
    #expect(try ScreenActivity.statusLine(Fixture.text("synthetic/screens/codex-done.txt")) == nil)
    #expect(ScreenActivity.statusLine("") == nil)
  }

  /// Huge or binary screens never blow up and never return more than one capped line.
  @Test func screenStatusLineIsCapped() {
    let line = "✶ Tinkering… (" + String(repeating: "y", count: 150) + ")"
    let screen = String(repeating: "noise\n", count: 10000) + line
    let result = ScreenActivity.statusLine(screen)
    #expect((result?.count ?? 0) <= WireLimits.maxActivityCharacters)
  }
}

/// Mac power from `pmset -g batt` and the host's display name (TAM-21).
@Suite(.timeLimit(.minutes(5)))
struct HostPowerTests {
  @Test func realACChargedOutput() throws {
    let power = try HostPowerParser.parse(Fixture.text("real/pmset/ac-charged.txt"))
    #expect(power == HostPower(onACPower: true, batteryPercent: 100, charging: false))
  }

  @Test func batteryChargingAndDesktop() throws {
    #expect(
      try HostPowerParser.parse(Fixture.text("synthetic/pmset/battery-discharging.txt"))
        == HostPower(onACPower: false, batteryPercent: 64, charging: false)
    )
    #expect(
      try HostPowerParser.parse(Fixture.text("synthetic/pmset/ac-charging.txt"))
        == HostPower(onACPower: true, batteryPercent: 41, charging: true)
    )
    #expect(
      try HostPowerParser.parse(Fixture.text("synthetic/pmset/desktop.txt"))
        == HostPower(onACPower: true, batteryPercent: nil, charging: nil)
    )
  }

  @Test func garbageIsNil() {
    #expect(HostPowerParser.parse("") == nil)
    #expect(HostPowerParser.parse("pmset: command not found") == nil)
    #expect(HostPowerParser.parse("Now drawing from 'AC Power'\n -InternalBattery-0\t900%; charged") ==
      HostPower(onACPower: true, batteryPercent: nil, charging: false))
  }

  @Test func hostNamePrefersTheComputerName() {
    #expect(HostConfig.preferredHostName(computerName: "Jakob's MacBook Pro", hostName: "macbook-pro-5.local")
      == "Jakob's MacBook Pro")
    #expect(HostConfig.preferredHostName(computerName: "  ", hostName: "macbook-pro-5.local") == "macbook-pro-5")
    #expect(HostConfig.preferredHostName(computerName: nil, hostName: "mini") == "mini")
    let long = HostConfig.preferredHostName(computerName: String(repeating: "m", count: 300), hostName: "x")
    #expect(long.count == 64)
  }

  /// The real default reads the Mac's ComputerName (what `scutil --get ComputerName` prints), not the
  /// `.local` hostname.
  @Test func defaultHostNameIsTheComputerName() {
    let name = HostConfig.defaultHostName()
    #expect(!name.isEmpty)
    #expect(!name.hasSuffix(".local"))
    if let computer = HostConfig.computerName(), !computer.isEmpty {
      #expect(name == String(computer.prefix(64)))
    }
  }

  /// `"hostName"` in config.json still overrides the default.
  @Test func configOverrideWins() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    _ = try temp.write("config.json", #"{"hostName": "studio"}"#)
    let config = try HostConfig.load(environment: ["TAMOK_DATA_DIR": temp.url.path])
    #expect(config.hostName == "studio")
  }
}

/// `gh pr view` → PR badge (TAM-32).
@Suite(.timeLimit(.minutes(5)))
struct PullRequestParserTests {
  @Test func parsesStatesAndChecks() throws {
    let open = try #require(PullRequestParser.badge(Fixture.data("synthetic/gh/pr-open-pending.json")))
    #expect(open.number == 3328 && open.state == .open && open.checks == .pending)
    #expect(open.url == "https://github.com/example/app/pull/3328")
    let draft = try #require(PullRequestParser.badge(Fixture.data("synthetic/gh/pr-draft-failing.json")))
    #expect(draft.state == .draft)
    #expect(draft.checks == .failing, "a failure wins over a pending check")
    let merged = try #require(PullRequestParser.badge(Fixture.data("synthetic/gh/pr-merged-passing.json")))
    #expect(merged.state == .merged)
    #expect(merged.checks == .passing)
    let closed = try #require(PullRequestParser.badge(Fixture.data("synthetic/gh/pr-closed-nochecks.json")))
    #expect(closed.state == .closed)
    #expect(closed.checks == nil)
  }

  @Test func rejectsMalformedOutput() {
    #expect(PullRequestParser.badge(Data()) == nil)
    #expect(PullRequestParser.badge(Data(#"{"state":"OPEN"}"#.utf8)) == nil)
    #expect(PullRequestParser.badge(Data(#"{"number":-1,"state":"OPEN"}"#.utf8)) == nil)
    #expect(PullRequestParser.badge(Data("no pull requests found".utf8)) == nil)
    // A URL that is not https://github-style is dropped, not passed to the phone.
    let odd = PullRequestParser.badge(Data(#"{"number":3,"state":"OPEN","url":"javascript:alert(1)"}"#.utf8))
    #expect(odd?.url == nil)
  }
}
