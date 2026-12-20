import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct RexCLIParserTests {
  @Test func parsesScrubbedFixtureAndSkipsNonTerminalBlocks() throws {
    let panes = try RexCLI.parseList(Fixture.data("rex/ls.json"))
    #expect(panes.map(\.blockId) == ["blk_claude01", "blk_codex02", "blk_shell03"])
    #expect(panes[0].sessionName == "work")
    #expect(panes[0].title == "claude — auth refactor")
    #expect(panes[0].cwd == "/Users/example/src/demo-app")
    #expect(panes[0].pid == 20001)
    #expect(panes[0].tty == "ttys058")
    #expect(panes[0].columns == 120 && panes[0].rows == 40)
    #expect(panes[2].columns == 100 && panes[2].rows == 30)
  }

  @Test func parsesTopLevelArrayAndNestedSizeObject() throws {
    let json = """
    [
      {
        "id": "term_01",
        "kind": "terminal",
        "session_name": "dev",
        "cwd": "file:///Users/example/my%20repo",
        "shell_pid": 4242,
        "tty_name": "ttys012",
        "size": { "columns": 132, "rows": 48 }
      }
    ]
    """
    let panes = try RexCLI.parseList(Data(json.utf8))
    #expect(panes.count == 1)
    #expect(panes[0].blockId == "term_01")
    #expect(panes[0].sessionName == "dev")
    #expect(panes[0].cwd == "/Users/example/my repo")
    #expect(panes[0].pid == 4242)
    #expect(panes[0].tty == "ttys012")
    #expect(panes[0].columns == 132 && panes[0].rows == 48)
  }

  @Test func failsLoudlyWhenListingIsMalformedOrRequiredFieldDisappears() {
    #expect(throws: RexCLIError.malformedListing) {
      _ = try RexCLI.parseList(Data("not json".utf8))
    }
    #expect(throws: RexCLIError.malformedListing) {
      _ = try RexCLI.parseList(Data("{\"unexpected\":[]}".utf8))
    }
    #expect(throws: RexCLIError.malformedListing) {
      _ = try RexCLI.parseList(Data(repeating: 0x20, count: RexCLI.maxOutputBytes + 1))
    }
    #expect(throws: RexCLIError.missingRequiredField("id")) {
      _ = try RexCLI.parseList(Data("{\"blocks\":[{\"type\":\"terminal\",\"title\":\"orphan\"}]}".utf8))
    }
    #expect(throws: RexCLIError.invalidIdentifier("--inject")) {
      _ = try RexCLI.parseList(Data("{\"blocks\":[{\"block_id\":\"--inject\"}]}".utf8))
    }
  }

  @Test func validatesBlockIdentifiersStrictly() {
    #expect(RexCLI.isValidIdentifier("blk_claude01"))
    #expect(RexCLI.isValidIdentifier("work:0.1-a"))
    #expect(!RexCLI.isValidIdentifier(""))
    #expect(!RexCLI.isValidIdentifier("-block"))
    #expect(!RexCLI.isValidIdentifier("--flag"))
    #expect(!RexCLI.isValidIdentifier("blk 1"))
    #expect(!RexCLI.isValidIdentifier("blk\n1"))
    #expect(!RexCLI.isValidIdentifier("blk\0"))
    #expect(!RexCLI.isValidIdentifier("../etc"))
    #expect(!RexCLI.isValidIdentifier(String(repeating: "a", count: RexCLI.maxIdentifierBytes + 1)))
  }

  @Test func mapsOSC7501ProgramStatusFields() throws {
    let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    let json = """
    {"blocks":[
      {"block_id":"blk_perm","program_status":{
        "state":"blocked","kind":"permission","app":"claude","title":"Run bash","msg":"Allow git status\\nnow?"
      }},
      {"block_id":"blk_work","program_status":{"state":"working","app":"codex","title":"Editing RexSource.swift"}},
      {"block_id":"blk_err","program_status":{"state":"error","msg":"Build failed"}},
      {"block_id":"blk_clear","program_status":{"state":"clear"}}
    ]}
    """
    let panes = try RexCLI.parseList(Data(json.utf8))
    #expect(panes.count == 4)

    let perm = try #require(panes[0].programStatus
      .flatMap { RexCLI.programStatusSummary(from: $0, changedAt: fixedDate) })
    #expect(perm.state == .needsYou(reason: .permission))
    #expect(perm.app == "claude")
    #expect(perm.activity == "Allow git status now?")
    #expect(perm.changedAt == fixedDate)

    let work = try #require(panes[1].programStatus
      .flatMap { RexCLI.programStatusSummary(from: $0, changedAt: fixedDate) })
    #expect(work.state == .working)
    #expect(work.activity == "Editing RexSource.swift")

    let err = try #require(panes[2].programStatus
      .flatMap { RexCLI.programStatusSummary(from: $0, changedAt: fixedDate) })
    #expect(err.state == .failed)
    #expect(err.activity == "Build failed")
    #expect(panes[3].programStatus == nil)
  }

  @Test func commandBuildersUseArgvOnlyAndStrictBounds() throws {
    let list = RexCLI.listRequest(executable: "/fake/rex")
    #expect(list.arguments == ["--autostart=false", "block", "ls", "--all", "--json"])
    #expect(list.timeout <= .seconds(3))
    #expect(list.maxOutputBytes <= 512 * 1024)

    let capture = try RexCLI.captureRequest(executable: "/fake/rex", blockId: "blk_1", escapes: true)
    #expect(capture.arguments == ["--autostart=false", "capture", "--block", "blk_1", "--format=vt"])
    #expect(capture.maxOutputBytes <= WireLimits.maxScreenBytes)

    let send = try RexCLI.sendTextRequest(executable: "/fake/rex", blockId: "blk_1", payload: Data("hi".utf8))
    #expect(send.arguments == ["--autostart=false", "send", "--block", "blk_1"])
    #expect(send.stdin == Data("hi".utf8))

    let submit = try RexCLI.sendTextRequest(
      executable: "/fake/rex", blockId: "blk_1", payload: Data("hi".utf8), submit: true
    )
    #expect(submit.arguments == ["--autostart=false", "send", "--block", "blk_1", "--submit"])

    let key = try RexCLI.sendKeyRequest(executable: "/fake/rex", blockId: "blk_1", key: .ctrlC)
    #expect(key.arguments == ["--autostart=false", "send-key", "--block", "blk_1", "--", "Ctrl+c"])

    #expect(throws: RexCLIError.invalidIdentifier("-bad")) {
      _ = try RexCLI.captureRequest(executable: "/fake/rex", blockId: "-bad", escapes: false)
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct RexSourceTests {
  @Test func returnsEmptyWithoutSpawningWhenRexBinaryIsMissing() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let source = RexSource(configuration: .init(rexPath: nil), runner: runner)
    let sessions = try await source.discover()
    #expect(sessions.isEmpty)
    #expect(runner.requests.isEmpty)
    await #expect(throws: SourceError.unknownSession("rex:blk_1")) {
      try await source.screen(sessionID: "rex:blk_1")
    }
  }

  @Test func probeReturnsInactiveImmediatelyWhenRexBinaryIsMissing() async {
    let runner = FakeCommandRunner { _ in .ok("") }
    let context = TerminalProbeContext(
      runner: runner,
      claude: ClaudeCodeEnricher(runner: runner),
      codex: CodexEnricher(),
      worktrees: WorktreeResolver(runner: runner),
      claimed: SharedValue([])
    )
    let missing = SourceRegistration.rexProbe(context, rexPath: nil)
    #expect(missing.id == "rex")
    #expect(missing.isInstalled?() == false)
    #expect(await missing.check() == .inactive)
    #expect(runner.requests.isEmpty)

    let running = SourceRegistration.rexProbe(context, rexPath: RexConformance.rex)
    #expect(running.isInstalled?() == true)
    #expect(await running.check() == .active)
    #expect(runner.requests.count == 1)
    #expect(runner.requests[0].arguments == ["--autostart=false", "block", "ls", "--all", "--json"])
  }

  @Test func capturesAnsiScreenAndSendsViaStdinWithBracketedPaste() async throws {
    let ansiFixture = try Fixture.text("rex/capture-ansi.txt")
    let (world, runner) = try await RexConformance.runningWithRunner(screen: ansiFixture)
    defer { world.cleanup() }
    _ = try await world.source.discover()

    let snap = try #require(try await world.source.screen(sessionID: "rex:blk_claude01"))
    #expect(snap.vt == TerminalText.screen(Data(ansiFixture.utf8)))
    #expect(snap.vt.contains("\u{1B}[1mClaude Code\u{1B}[0m"))
    #expect(snap.columns == 120 && snap.rows == 40)

    try await world.source.send(text: "hello", sessionID: "rex:blk_claude01")
    let calls = runner.requests.filter { $0.executable == RexConformance.rex }
    #expect(calls
      .contains { $0.arguments == ["--autostart=false", "capture", "--block", "blk_claude01", "--format=vt"] })
    let sendCall = try #require(calls
      .first { $0.arguments == ["--autostart=false", "send", "--block", "blk_claude01"] })
    #expect(sendCall.stdin == Data(CanonicalKeys.bracketed("hello").utf8))
    #expect(calls
      .contains { $0.arguments == ["--autostart=false", "send-key", "--block", "blk_claude01", "--", "Enter"] })
  }

  @Test func appliesOSC7501ProgramStatusAndPreservesChangedAtAcrossPolls() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let t1 = t0.addingTimeInterval(30)
    let clock = Mutex(t0)
    let listing = """
    {
      "blocks": [
        {
          "block_id": "blk_shell03",
          "type": "com.superlogical.terminal",
          "session": "work",
          "title": "claude",
          "cwd": "/Users/example/src/demo-app",
          "pid": 20003,
          "tty": "/dev/ttys050",
          "program_status": {
            "state": "blocked",
            "kind": "question",
            "app": "claude",
            "msg": "Choose a target branch"
          }
        }
      ]
    }
    """
    let runner = FakeCommandRunner { request in
      if request.executable == RexConformance.rex {
        return RexConformance.verb(request) == "ls" ? .ok(listing) : .ok("")
      }
      if request.executable == "/bin/ps" {
        return .ok(RexConformance.processesWithoutTTY)
      }
      return home.respondCommon(request)
    }
    var config = RexSource.Configuration(rexPath: RexConformance.rex, enterDelay: .milliseconds(1))
    config.now = { clock.withLock { $0 } }
    let source = RexSource(
      configuration: config, runner: runner, claude: home.claude(runner: runner),
      codex: home.codex(), worktrees: WorktreeResolver(runner: runner)
    )

    let first = try #require(try await source.discover().first)
    #expect(first.state == .needsYou(reason: .question))
    #expect(first.statusSource == .programStatus)
    #expect(first.updatedAt == t0)
    #expect(first.inboxRow?.activityLine == "Choose a target branch")

    clock.withLock { $0 = t1 }
    let second = try #require(try await source.discover().first)
    #expect(second.state == .needsYou(reason: .question))
    #expect(second.updatedAt == t0)
  }

  @Test func refusesWriteWhenBlockVanishedOrChangedPID() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let initialList = try Fixture.text("rex/ls.json")
    let listing = Mutex(initialList)
    let processes = Mutex(RexConformance.processesWithoutTTY)
    let runner = FakeCommandRunner { request in
      if request.executable == RexConformance.rex {
        switch RexConformance.verb(request) {
        case "ls": return .ok(listing.withLock { $0 })
        case "capture": return .ok("")
        case "send", "send-key": return .ok("")
        default: return nil
        }
      }
      if request.executable == "/bin/ps" {
        return .ok(processes.withLock { $0 })
      }
      return home.respondCommon(request)
    }
    let source = RexConformance.makeSource(home: home, runner: runner)
    _ = try await source.discover()

    // Case 1: Block vanished between discover() and send().
    listing.withLock { $0 = "{\"blocks\":[]}" }
    await #expect(throws: SourceError.stalePrompt) {
      try await source.send(text: "should not send", sessionID: "rex:blk_claude01")
    }
    #expect(RexConformance.received(runner).isEmpty)

    // Case 2: Block PID changed (pane recycled).
    listing.withLock { $0 = initialList.replacingOccurrences(of: "\"pid\": 20001", with: "\"pid\": 99999") }
    await #expect(throws: SourceError.stalePrompt) {
      try await source.paste(text: "should not paste", sessionID: "rex:blk_claude01")
    }
    #expect(RexConformance.received(runner).isEmpty)

    // Case 3: Foreground Claude agent exited (only zsh remains on PID 20001).
    listing.withLock { $0 = initialList }
    processes.withLock { $0 = "50000 1 rex-server\n20001 50000 -zsh\n" }
    await #expect(throws: SourceError.stalePrompt) {
      try await source.send(key: .enter, sessionID: "rex:blk_claude01")
    }
    #expect(RexConformance.received(runner).isEmpty)
  }
}
