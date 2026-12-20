import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ZellijParserTests {
  @Test func sessionNamesSkipSessionsWaitingToBeResurrected() throws {
    #expect(try ZellijParsers.sessions(Fixture.text("real/zellij/list-sessions.txt")) == ["work", "scratch"])
    let output = """
    alpha [Created 2h ago] (EXITED - attach to resurrect)
    my session [Created 5m ago]\u{20}
    -evil [Created 1s ago]
    """
    #expect(ZellijParsers.sessions(output) == ["my session"])
  }

  @Test func panesFromTheRecordedListSkipPluginsAndExitedPanes() throws {
    let work = try ZellijParsers.panes(Fixture.data("real/zellij/work-list-panes.json"), session: "work")
    #expect(work.map(\.target) == ["terminal_0", "terminal_1"])
    #expect(work[0].command == "claude")
    #expect(work[0].cwd == AgentHome.claudeCwd)
    #expect(work[0].columns == 24 && work[0].rows == 47)
    let scratch = try ZellijParsers.panes(Fixture.data("real/zellij/scratch-list-panes.json"), session: "scratch")
    // terminal_1 ran `sh -c 'exit 3'`: exited and held, with no command or cwd.
    #expect(scratch.map(\.target) == ["terminal_0"])
    #expect(scratch[0].title == "Pane #1" && ZellijParsers.isDefaultTitle("Pane #1"))
    #expect(scratch[0].command == "/bin/zsh")
    #expect(ZellijParsers.panes(Data("not json".utf8), session: "x").isEmpty)
  }

  @Test func socketDirectoryFollowsTheEnvironmentElseTmpdir() {
    let custom = ZellijParsers.socketDirectory(environment: ["ZELLIJ_SOCKET_DIR": "/s"], uid: 501)
    #expect(custom == "/s/contract_version_1")
    let temp = ZellijParsers.socketDirectory(environment: ["TMPDIR": "/var/folders/x/T/"], uid: 501)
    #expect(temp == "/var/folders/x/T/zellij-501/contract_version_1")
  }

  @Test func keysUseSendKeysNamesAndPrintableCharactersAsText() {
    #expect(ZellijParsers.keyAction(.escape) == ("send-keys", "Esc"))
    #expect(ZellijParsers.keyAction(.shiftTab) == ("send-keys", "Shift Tab"))
    #expect(ZellijParsers.keyAction(.ctrlR) == ("send-keys", "Ctrl r"))
    #expect(ZellijParsers.keyAction(.one) == ("write-chars", "1"))
    #expect(ZellijParsers.keyAction(.no) == ("write-chars", "n"))
  }
}

/// ZellijSource with a fake runner: the exact arguments. Nothing real is run.
@Suite(.timeLimit(.minutes(5)))
struct ZellijSourceTests {
  @Test func readsOnlyWithListAndDumpAndNeverStartsAServer() async throws {
    let (world, runner) = try await ZellijConformance.runningWithRunner(screen: "screen")
    defer { world.cleanup() }
    _ = try await world.source.discover()
    _ = try await world.source.screen(sessionID: "zellij:work:terminal_0")
    let calls = runner.requests.filter { $0.executable == ZellijConformance.zellij }.map(\.arguments)
    #expect(calls.first == ["list-sessions", "-n"])
    #expect(calls.contains(["--session", "work", "action", "list-panes", "-a", "-j"]))
    #expect(calls.contains(["--session", "work", "action", "dump-screen", "--pane-id", "terminal_0", "--ansi"]))
    #expect(!calls.contains { $0.contains("attach") || $0.contains("--create-background") || $0.contains("run") })
  }

  /// Zellij takes pasted text only as a command argument, so no user text is sent: summaries lack `.sendText`
  /// and both text writes refuse without running Zellij.
  @Test func textIsRefusedWithoutRunningZellij() async throws {
    let (world, runner) = try await ZellijConformance.runningWithRunner(screen: "")
    defer { world.cleanup() }
    let sessions = try await world.source.discover()
    #expect(!sessions.isEmpty && !sessions.contains { $0.capabilities.contains(.sendText) })
    let before = runner.requests.count
    await #expect(throws: SourceError.notSupported) {
      try await world.source.send(text: "--help", sessionID: "zellij:scratch:terminal_0")
    }
    await #expect(throws: SourceError.notSupported) {
      try await world.source.paste(text: "--help", sessionID: "zellij:scratch:terminal_0")
    }
    #expect(runner.requests.count == before)
  }

  /// Two panes with the same command in the same directory cannot be told apart by Zellij's list: neither
  /// gets the agent's status or transcript (a guess could show one session's transcript under the other).
  @Test func aTiedMatchGetsNoEnrichmentRatherThanAGuess() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let pane: [String: Any] = [
      "id": 0, "is_plugin": false, "exited": false, "is_held": false, "title": "claude",
      "pane_command": "claude", "pane_cwd": AgentHome.claudeCwd,
    ]
    var second = pane
    second["id"] = 1
    let list = String(bytes: JSONTest.data([pane, second]), encoding: .utf8) ?? ""
    let runner = FakeCommandRunner { request in
      if request.executable == ZellijConformance.zellij {
        return ZellijConformance.verb(request) == "list-sessions" ? .ok("work [Created 1s ago] \n") : .ok(list)
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok("40001 1 zellij --server /s/x\n30001 40001 claude\n30009 40001 claude\n")
      }
      if request.executable == "/usr/sbin/lsof" {
        return .ok("p30001\nn\(AgentHome.claudeCwd)\np30009\nn\(AgentHome.claudeCwd)\n")
      }
      return home.respondCommon(request)
    }
    let source = ZellijConformance.makeSource(home: home, runner: runner)
    let sessions = try await source.discover()
    #expect(sessions.count == 2)
    #expect(sessions.allSatisfy { $0.agent == "claude" && $0.state == .unknown })
    #expect(sessions.allSatisfy { !$0.capabilities.contains(.readTranscript) })
  }
}
