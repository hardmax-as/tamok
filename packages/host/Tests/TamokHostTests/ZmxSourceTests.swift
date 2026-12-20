#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ZmxParserTests {
  @Test func realListOutputKeepsItsFields() throws {
    let output = try Fixture.text("real/zmx/ls.txt")
    for line in output.split(separator: "\n") {
      for key in ["name=", "pid=", "clients=", "created="] {
        #expect(line.contains(key), "zmx ls lost \(key)")
      }
    }
    let entries = ZmxParsers.list(output)
    #expect(entries.count == output.split(separator: "\n").count)
    #expect(entries.contains { $0.name.hasPrefix("supa-") && $0.command != nil && $0.cwd != nil })
    // A finished `run -d` task: `ended`/`exit_code` but no `cmd`.
    #expect(entries.contains { $0.command == nil })
  }

  @Test func parsesCurrentMarkerLabelsAndSkipsErrors() {
    let output = [
      "→ name=dev\tpid=42\tclients=2\tcreated=1795800000\tcwd=/tmp/a b\tcmd=zsh\tproject=api\trole=worker",
      "  name=gone\terr=ConnectionRefused\tstatus=cleaning up",
      "  name=other\tpid=43\tclients=0\tcreated=1795800001",
      "garbage",
    ].joined(separator: "\n")
    let entries = ZmxParsers.list(output)
    #expect(entries.map(\.name) == ["dev", "other"])
    #expect(entries[0].isCurrent)
    #expect(entries[0].labels == ["project": "api", "role": "worker"])
    #expect(entries[0].cwd == "/tmp/a b")
    #expect(entries[0].created == Date(timeIntervalSince1970: 1_795_800_000))
    #expect(!entries[1].isCurrent)
  }

  @Test func labelsFromGet() {
    #expect(ZmxParsers.labels("project=zmx env=prd\n") == ["project": "zmx", "env": "prd"])
    #expect(ZmxParsers.labels("").isEmpty)
  }

  @Test func keyBytesMatchThePrototype() {
    #expect(ZmxParsers.bytes(for: .enter) == "\r")
    #expect(ZmxParsers.bytes(for: .escape) == "\u{1B}")
    #expect(ZmxParsers.bytes(for: .shiftTab) == "\u{1B}[Z")
    #expect(ZmxParsers.bytes(for: .up) == "\u{1B}[A")
    #expect(ZmxParsers.bytes(for: .left) == "\u{1B}[D")
    #expect(ZmxParsers.bytes(for: .ctrlC) == "\u{03}")
    #expect(ZmxParsers.bytes(for: .two) == "2")
    #expect(ZmxParsers.bytes(for: .no) == "n")
  }

  @Test func addressableNames() {
    #expect(ZmxParsers.isAddressable("supa-2f1c9a4e-0000-4000-8000-000000000000"))
    #expect(!ZmxParsers.isAddressable("-d"))
    #expect(!ZmxParsers.isAddressable("a b"))
    #expect(!ZmxParsers.isAddressable(""))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct AgentProcessTests {
  let table = ProcessTable(psOutput: """
    100     1 /usr/bin/login -flp example /bin/bash --noprofile --norc -c exec -l /bin/zsh
    101   100 -zsh
    102   101 /Users/example/.local/bin/claude --dangerously-skip-permissions
    200     1 /usr/bin/login -flp example /bin/zsh
    201   200 -zsh
    202   201 node /opt/homebrew/bin/vite
    203   201 codex --model gpt-5
    300     1 /usr/bin/login -flp example /bin/zsh
    301   300 -zsh
    400     1 vim notes.md
  """)

  @Test func findsAgentsBehindLoginAndShell() {
    let claude = AgentProcessFinder.find(root: 100, in: table)
    #expect(claude == AgentProcessMatch(shellPid: 101, foregroundPid: 102, agent: .claude))
    // An agent child wins over an older non-agent sibling.
    let codex = AgentProcessFinder.find(root: 200, in: table)
    #expect(codex.agent == .codex && codex.agentPid == 203)
    let shell = AgentProcessFinder.find(root: 300, in: table)
    #expect(shell == AgentProcessMatch(shellPid: 301, foregroundPid: nil, agent: nil))
    let direct = AgentProcessFinder.find(root: 400, in: table)
    #expect(direct.foregroundPid == 400 && direct.agent == nil)
    #expect(AgentProcessFinder.find(root: 999, in: table).foregroundPid == nil)
  }

  @Test func recognisesAgentCommands() {
    #expect(AgentProcessFinder.agent(of: "claude") == .claude)
    #expect(AgentProcessFinder.agent(of: "/Users/x/.local/share/claude/versions/2.1.332 --resume") == .claude)
    let npmClaude = "node /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js"
    #expect(AgentProcessFinder.agent(of: npmClaude) == .claude)
    #expect(AgentProcessFinder.agent(of: "node /opt/homebrew/bin/codex") == .codex)
    #expect(AgentProcessFinder.agent(of: "/opt/homebrew/Cellar/opencode/2.4.1/bin/opencode") == .opencode)
    #expect(AgentProcessFinder.agent(of: "node server.js") == nil)
  }

  /// lsof prints non-ASCII bytes as `\xNN` (for example "Søknad" arrives as "S\xc3\xb8knad").
  @Test func lsofEscapesAreDecodedToUTF8() {
    let lsof = #"p7\nfcwd\nn/Users/example/Documents/S\xc3\xb8knad\np8\nfcwd\nn/Users/example/back\\slash\n"#
      .replacingOccurrences(of: #"\n"#, with: "\n")
    let expected: [Int32: String] = [7: "/Users/example/Documents/Søknad", 8: #"/Users/example/back\slash"#]
    #expect(ProcessInspector.parseLsof(lsof) == expected)
    #expect(ProcessInspector.decodeLsofName(#"/tmp/caf\xc3\xa9 \xe2\x9c\x93"#) == "/tmp/café ✓")
    #expect(ProcessInspector.decodeLsofName(#"/tmp/odd\xZZ"#) == #"/tmp/odd\xZZ"#)
  }

  @Test func parsesLsofAndStartTimes() {
    let lsof = "p102\nfcwd\nn/Users/example/repo\np201\nfcwd\nn/Users/example/with space\n"
    #expect(ProcessInspector.parseLsof(lsof) == [102: "/Users/example/repo", 201: "/Users/example/with space"])
    let utc = TimeZone(identifier: "UTC") ?? .current
    let output = "  203 Fri Nov 27 10:00:00 2026\n  204 Sat Nov  7 09:05:01 2026\n"
    let starts = ProcessInspector.parseStartTimes(output, timeZone: utc)
    #expect(starts[203] == ISODate.parse("2026-11-27T10:00:00Z"))
    #expect(starts[204] == ISODate.parse("2026-11-07T09:05:01Z"))
  }
}

/// ZmxSource end to end with a fake runner and fixture directories. Nothing real is run or written.
@Suite(.timeLimit(.minutes(5)))
struct ZmxSourceTests {
  static let zmx = "/fake/zmx"
  static let sessionID = "11111111-2222-4333-8444-555555555555"
  static let threadID = "019d0000-0000-7000-8000-00000000000a"

  struct World {
    let temp: TempDirectory
    let runner: FakeCommandRunner
    let source: ZmxSource
    let transport: ZmxFixtureTransport
  }

  struct InstanceProvider: Sendable {
    let resolve: @Sendable (ZmxSessionEntry) -> UUID?
  }

  /// `claudeTranscript` replaces the real transcript fixture; `override` answers requests first;
  /// `screens` is what `zmx history <name> --screen` prints per session (plain text; empty by default).
  static func makeWorld(
    claudeTranscript: String? = nil,
    screens: [String: String] = [:],
    devices: [Int32: dev_t] = [:],
    includeShellSessions: Bool = true,
    instance: InstanceProvider = .init(resolve: ZmxFixtureTransport.instance),
    override: (@Sendable (CommandRequest) -> CommandResult?)? = nil
  ) throws -> World {
    let temp = try TempDirectory()
    let start = Date().addingTimeInterval(-600)
    // ~/.claude: state file and transcript for pid 30001.
    let claudeSession: [String: Any] = [
      "pid": 30001, "sessionId": sessionID, "cwd": "/Users/example/claude-repo/.claude/worktrees/agent-1",
      "status": "busy", "name": "n", "statusUpdatedAt": 1_795_800_100_000,
    ]
    _ = try temp.write("claude/sessions/30001.json", JSONTest.data(claudeSession))
    let slug = ClaudeParsers.projectSlug(cwd: "/Users/example/claude-repo/.claude/worktrees/agent-1")
    _ = try temp.write(
      "claude/projects/\(slug)/\(sessionID).jsonl",
      claudeTranscript ?? Fixture.text("real/claude/transcript.jsonl")
    )
    // ~/.codex: one rollout in the codex cwd.
    var rollout = try Fixture.text("real/codex/rollout.jsonl").split(separator: "\n").map(String.init)
    rollout[0] = JSONTest.line(["type": "session_meta", "payload": [
      "id": threadID, "cwd": "/Users/example/codex-repo", "timestamp": "2026-11-27T10:00:00Z",
    ]])
    _ = try temp.write(
      "codex/sessions/2026/11/27/rollout-2026-11-27T10-00-00-\(threadID).jsonl",
      rollout.joined(separator: "\n") + "\n", modified: start.addingTimeInterval(60)
    )

    let lstart: String = {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
      return formatter.string(from: start)
    }()
    let runner = FakeCommandRunner { request in
      override?(request) ?? respond(request, lstart: lstart, screens: screens)
    }
    let claude = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url.appending(path: "claude"), claudeExecutable: "/fake/claude"),
      runner: runner
    )
    let codex = CodexEnricher(configuration: .init(baseDirectory: temp.url.appending(path: "codex")))
    var config = ZmxSource.Configuration(
      zmxPath: zmx, includeShellSessions: includeShellSessions, enterDelay: .milliseconds(1)
    )
    let transport = ZmxFixtureTransport()
    config.openTerminal = transport.open
    config.instanceID = instance.resolve
    config.controllingTTY = { devices[$0] }
    let source = ZmxSource(
      configuration: config,
      runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    return World(temp: temp, runner: runner, source: source, transport: transport)
  }

  static func respond(_ request: CommandRequest, lstart: String, screens: [String: String] = [:]) -> CommandResult? {
    switch request.executable {
    case zmx: zmxReply(request.arguments, screens: screens)
    case "/bin/ps": .ok(request.arguments.first == "-axo" ? psSnapshot : "30002 \(lstart)\n")
    case "/usr/sbin/lsof": .ok(lsofOutput)
    case "/fake/claude": CommandResult(status: 1, stdout: Data())
    case "/usr/bin/git": gitReply(request.arguments)
    default: nil
    }
  }

  static func zmxReply(_ args: [String], screens: [String: String] = [:]) -> CommandResult? {
    switch args.first {
    case "version": .ok("zmx\t0.8.1\nsocket_dir\t/fixture")
    case "ls": .ok(zmxList)
    case "history" where args.contains("--vt"): .ok("\u{1B}[1mscreen\u{1B}[0m")
    case "history": .ok(screens[args[1]] ?? "")
    case "send", "get": .ok("")
    default: nil
    }
  }

  static func gitReply(_ args: [String]) -> CommandResult {
    let cwd = args[1]
    guard args.contains("--show-toplevel") else { return .ok("agent-1\n") }
    guard cwd.hasPrefix("/Users/example/claude-repo") else { return CommandResult(status: 128, stdout: Data()) }
    return .ok("\(cwd)\n/Users/example/claude-repo/.git\n")
  }

  static let zmxList = """
  name=supa-claude\tpid=10001\tclients=1\tcreated=1795800000\tcwd=/Users/example/claude-repo\tcmd=login
  name=supa-codex\tpid=10002\tclients=1\tcreated=1795800000\tcwd=/Users/example/codex-repo\tcmd=login
  name=plain\tpid=10003\tclients=0\tcreated=1795800000\tcwd=/Users/example/plain\ttitle=notes
  name=-d\tpid=10004\tclients=0\tcreated=1795800000\tended=1795800001\texit_code=127
  """

  static let psSnapshot = """
  10001 1 /usr/bin/login -flp example /bin/zsh
  20001 10001 -zsh
  30001 20001 claude
  10002 1 /usr/bin/login -flp example /bin/zsh
  20002 10002 -zsh
  30002 20002 codex
  10003 1 /usr/bin/login -flp example /bin/zsh
  20003 10003 -zsh
  """

  static let lsofOutput = [
    "p30001", "n/Users/example/claude-repo/.claude/worktrees/agent-1",
    "p30002", "n/Users/example/codex-repo",
    "p20003", "n/Users/example/plain",
  ].joined(separator: "\n")

  @Test func discoversAgentsAndShellsWithStatusAndRepo() async throws {
    let world = try Self.makeWorld()
    defer { world.temp.cleanup() }
    let sessions = try await world.source.discover()
    #expect(sessions.map { $0.id.prefix { $0 != "~" } } == ["zmx:supa-claude", "zmx:supa-codex", "zmx:plain"])

    let claude = sessions[0]
    #expect(claude.terminalInstance != nil)
    #expect(claude.agent == "claude")
    #expect(claude.source == "zmx")
    #expect(claude.state == .working)
    #expect(claude.statusSource == .stateFile)
    #expect(claude.cwd == "/Users/example/claude-repo/.claude/worktrees/agent-1")
    #expect(claude.repoRoot == "/Users/example/claude-repo")
    #expect(claude.branch == "agent-1")
    #expect(claude.title.hasPrefix("customTitle placeholder"))
    #expect(claude.capabilities == [
      .readScreen, .readTerminalHistory, .readTranscript, .sendText, .sendKeys, .liveDraft,
    ])

    let codex = sessions[1]
    #expect(codex.agent == "codex")
    #expect(codex.state == .idle)
    #expect(codex.repoRoot == nil)
    #expect(codex.capabilities.contains(.readTranscript))

    let shell = sessions[2]
    #expect(shell.agent == "shell")
    #expect(shell.state == .idle)
    #expect(shell.title == "notes")
    #expect(!shell.capabilities.contains(.readTranscript))
    // One ps snapshot and one batched lsof per discovery.
    #expect(world.runner.requests("/bin/ps", ["-axo"]).count == 1)
    #expect(world.runner.requests("lsof", ["-a"]).count == 1)
  }

  @Test func transcriptAndScreen() async throws {
    let world = try Self.makeWorld()
    defer { world.temp.cleanup() }
    _ = try await world.source.discover()
    let claude = try await world.source.transcript(sessionID: world.selection("supa-claude"), limit: 4)
    #expect(claude.count == 4)
    let codex = try await world.source.transcript(sessionID: world.selection("supa-codex"), limit: 50)
    #expect(codex.contains { $0.role == .assistant })
    await #expect(throws: SourceError.notSupported) {
      try await world.source.transcript(sessionID: world.selection("plain"), limit: 10)
    }
    let screen = try await world.source.screen(sessionID: world.selection("plain"))
    #expect(screen?.vt == "\u{1B}[1mscreen\u{1B}[0m")
    let history = try #require(world.runner.requests(Self.zmx, ["history"]).first { $0.arguments.contains("--vt") })
    #expect(history.arguments == ["history", "plain", "--vt", "--screen"])
    #expect(history.maxOutputBytes == WireLimits.maxScreenBytes)
  }

  @Test func wideCodexScreenUsesShellPTYDimensions() async throws {
    let vt = "\u{1B}[40;1H\u{1B}[48;5;240m› " + String(repeating: " ", count: 130) + "\u{1B}[0m"
    var controllerFD: Int32 = -1
    var terminalFD: Int32 = -1
    var size = winsize(ws_row: 42, ws_col: 132, ws_xpixel: 0, ws_ypixel: 0)
    try #require(openpty(&controllerFD, &terminalFD, nil, nil, &size) == 0)
    defer {
      close(controllerFD)
      close(terminalFD)
    }
    var status = stat()
    try #require(fstat(terminalFD, &status) == 0)
    let device = status.st_rdev
    let world = try Self.makeWorld(devices: [20002: device], override: { request in
      request.arguments == ["history", "supa-codex", "--vt", "--screen"] ? .ok(vt) : nil
    })
    defer { world.temp.cleanup() }
    let selected = try await world.selection("supa-codex")
    let before = world.runner.requests.count
    for rows in [42, 42, 35] {
      // Only this test's disposable PTY changes size; its screen bytes stay identical.
      if rows != Int(size.ws_row) {
        size.ws_row = UInt16(rows)
        try #require(ioctl(controllerFD, UInt(TIOCSWINSZ), &size) == 0)
      }
      let screen = try #require(try await world.source.screen(sessionID: selected))
      #expect(screen.vt == vt)
      #expect(screen.columns == 132)
      #expect(screen.rows == rows)
    }
    let reads = world.runner.requests.dropFirst(before)
    #expect(reads.count == 3)
    #expect(reads.allSatisfy {
      $0.executable == Self.zmx && $0.arguments == ["history", "supa-codex", "--vt", "--screen"]
    })
  }

  @Test func missingShellOrPTYLeavesSizeUnknown() async throws {
    #expect(ZmxScreenSizeReader.device(shellPID: -1) == nil)
    var reader = ZmxScreenSizeReader()
    #expect(reader.read(device: nil) == nil)
    let world = try Self.makeWorld()
    defer { world.temp.cleanup() }
    let screen = try #require(try await world.source.screen(sessionID: world.selection("supa-codex")))
    #expect(screen.columns == nil && screen.rows == nil)
  }

  @Test func sendUsesBracketedPasteThenEnterOnTheSelectedPeer() async throws {
    let world = try Self.makeWorld()
    defer { world.temp.cleanup() }
    try await world.source.send(text: "line one\nline two\u{1B}[201~\0", sessionID: world.selection("supa-claude"))
    try await world.source.send(key: .shiftTab, sessionID: world.selection("supa-claude"))
    let sends = world.transport.writes
    #expect(sends.map(\.target) == Array(repeating: "supa-claude", count: 3))
    let payloads = sends.map(\.bytes)
    #expect(payloads == ["\u{1B}[200~line one\nline two\u{1B}[201~", "\r", "\u{1B}[Z"])
    // Never attach, resize, kill or set labels.
    let forbidden = ["attach", "kill", "set", "clear", "run", "write", "print", "detach"]
    let zmxCalls = world.runner.requests.filter { $0.executable == Self.zmx }
    #expect(!zmxCalls.contains { forbidden.contains($0.arguments.first ?? "") })
  }

  @Test func unknownSessionsAreRefused() async throws {
    let world = try Self.makeWorld()
    defer { world.temp.cleanup() }
    await #expect(throws: SourceError.unknownSession("zmx:nope")) {
      try await world.source.send(text: "hi", sessionID: "zmx:nope")
    }
    await #expect(throws: SourceError.unknownSession("zmx:-d")) {
      try await world.source.send(key: .enter, sessionID: "zmx:-d")
    }
    await #expect(throws: SourceError.unknownSession("herdr:w1:p1")) {
      try await world.source.screen(sessionID: "herdr:w1:p1")
    }
    #expect(world.runner.requests(Self.zmx, ["send"]).isEmpty)
    await #expect(throws: SourceError.notSupported) {
      try await world.source.answer(permissionID: "p", decision: .allow, sessionID: "zmx:supa-claude")
    }
  }
}
