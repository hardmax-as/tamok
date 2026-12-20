import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TmuxParserTests {
  @Test func listFormatUsesOnlyDocumentedVariablesWithTheTitleLast() {
    let fields = TmuxParsers.listFormat.split(separator: "\t").map(String.init)
    #expect(fields == [
      "#{pane_id}", "#{pane_pid}", "#{session_name}", "#{window_index}", "#{pane_index}", "#{pane_dead}",
      "#{pane_width}", "#{pane_height}", "#{session_attached}", "#{pane_current_path}", "#{pane_title}",
    ])
  }

  /// Recorded from tmux 3.8 (docs/versions/2026-11-28-tmux-cli.md): `list-panes -a` sorts by session name, a
  /// dead pane has an empty `pane_pid` and `pane_current_path`, and tmux drops control characters (a tab) from
  /// a title set with OSC 2.
  @Test func parsesRecordedPanesAndSkipsTheDeadOne() throws {
    let panes = try TmuxParsers.panes(Fixture.text("real/tmux/list-panes.txt"))
    #expect(panes.map(\.paneId) == ["%2", "%0", "%1"])
    let claude = try #require(panes.first { $0.paneId == "%0" })
    #expect(claude.pid == 20001)
    #expect(claude.session == "work")
    #expect(claude.columns == 200 && claude.rows == 50)
    #expect(!claude.attached)
    #expect(claude.currentPath == "/Users/example/claude-repo/.claude/worktrees/agent-1")
    #expect(claude.title == "✳ Fix the login bug")
    #expect(panes[0].title == "noteswith a tab")
    #expect(panes[0].rows == 12)
    #expect(TmuxParsers.panes("garbage\n%x\tnot-a-pid\n").isEmpty)
    // A title with a tab (tmux strips them, an older tmux might not) stays in the last field.
    let tabbed = TmuxParsers.panes("%9\t1\ts\t0\t0\t0\t80\t24\t1\t/x\ta\tb\n")
    #expect(tabbed.first?.title == "a\tb" && tabbed.first?.attached == true)
  }

  @Test func keyArgumentsUseKeyNamesAndLiteralCharacters() {
    #expect(TmuxParsers.keyArguments(.escape) == ["Escape"])
    #expect(TmuxParsers.keyArguments(.shiftTab) == ["BTab"])
    #expect(TmuxParsers.keyArguments(.backspace) == ["BSpace"])
    #expect(TmuxParsers.keyArguments(.ctrlC) == ["C-c"])
    #expect(TmuxParsers.keyArguments(.ctrlR) == ["C-r"])
    #expect(TmuxParsers.keyArguments(.up) == ["Up"])
    // Printable keys are sent literally, so "1" or "y" can never be read as a key name.
    #expect(TmuxParsers.keyArguments(.one) == ["-l", "1"])
    #expect(TmuxParsers.keyArguments(.yes) == ["-l", "y"])
  }

  @Test func paneIdsAndSocketNames() {
    #expect(TmuxParsers.isPaneID("%0") && TmuxParsers.isPaneID("%123"))
    #expect(!TmuxParsers.isPaneID("%") && !TmuxParsers.isPaneID("-t") && !TmuxParsers.isPaneID("%1;kill-server"))
    #expect(TmuxParsers.socketName("/private/tmp/tmux-501/default") == "default")
  }

  @Test func socketDirectoryFollowsTmuxTmpdirElseTmp() {
    #expect(TmuxParsers.socketDirectory(environment: [:], uid: 501) == "/tmp/tmux-501")
    let custom = TmuxParsers.socketDirectory(environment: ["TMUX_TMPDIR": "/var/run/me/"], uid: 501)
    #expect(custom == "/var/run/me/tmux-501")
  }
}

/// TmuxSource with a fake runner: the exact arguments. Nothing real is run.
@Suite(.timeLimit(.minutes(5)))
struct TmuxSourceTests {
  @Test func readsWithListPanesAndCapturePaneOnly() async throws {
    let (world, runner) = try await TmuxConformance.runningWithRunner(screen: "screen")
    defer { world.cleanup() }
    _ = try await world.source.discover()
    _ = try await world.source.screen(sessionID: "tmux:default:%0")
    let tmuxCalls = runner.requests.filter { $0.executable == TmuxConformance.tmux }.map(\.arguments)
    let socket = TmuxConformance.socket
    #expect(tmuxCalls.first == ["-S", socket, "list-panes", "-a", "-F", TmuxParsers.listFormat])
    #expect(tmuxCalls.contains(["-S", socket, "capture-pane", "-p", "-e", "-t", "%0"]))
    let capture = try #require(runner.requests.first { $0.arguments.contains("-e") })
    #expect(capture.maxOutputBytes == WireLimits.maxScreenBytes)
    // Reading never resizes, attaches, starts or kills anything.
    let verbs = Set(tmuxCalls.map { $0[2] })
    #expect(verbs.isSubset(of: ["list-panes", "capture-pane"]))
  }

  @Test func sendLoadsTheTextFromStdinThenPastesBracketedThenPressesEnter() async throws {
    let (world, runner) = try await TmuxConformance.runningWithRunner(screen: "")
    defer { world.cleanup() }
    _ = try await world.source.discover()
    try await world.source.send(text: "hello\nworld", sessionID: "tmux:default:%0")
    let writeVerbs: Set = ["load-buffer", "paste-buffer", "send-keys", "delete-buffer"]
    let writes = runner.requests.filter { writeVerbs.contains(TmuxConformance.verb($0)) }
    #expect(writes.count == 3)
    let load = writes[0].arguments
    let buffer = try #require(TmuxConformance.value("-b", in: load))
    #expect(buffer.hasPrefix("tamok-"))
    #expect(load == ["-S", TmuxConformance.socket, "load-buffer", "-b", buffer, "-"])
    #expect(writes[0].stdin == Data("hello\nworld".utf8))
    // The text never appears in an argument (and so never in `ps`).
    #expect(!writes.contains { $0.arguments.contains { $0.contains("hello") } })
    #expect(writes[1].arguments == [
      "-S", TmuxConformance.socket, "paste-buffer", "-p", "-r", "-d", "-b", buffer, "-t", "%0",
    ])
    #expect(writes[2].arguments == ["-S", TmuxConformance.socket, "send-keys", "-t", "%0", "Enter"])
  }

  @Test func aFailedPasteDeletesItsBuffer() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let list = try Fixture.text("real/tmux/list-panes.txt")
    let runner = FakeCommandRunner { request in
      switch TmuxConformance.verb(request) {
      case "list-panes": .ok(list)
      case "paste-buffer": CommandResult(status: 1, stdout: Data())
      case "load-buffer", "delete-buffer", "send-keys": .ok("")
      default:
        if request.executable == "/bin/ps" {
          .ok(TmuxConformance.processes)
        } else {
          home.respondCommon(request)
        }
      }
    }
    let source = TmuxConformance.makeSource(home: home, runner: runner, sockets: [TmuxConformance.socket])
    _ = try await source.discover()
    await #expect(throws: SourceError.self) {
      try await source.send(text: "hi", sessionID: "tmux:default:%0")
    }
    #expect(runner.requests.map(TmuxConformance.verb).contains("delete-buffer"))
    #expect(!runner.requests.map(TmuxConformance.verb).contains("send-keys"))
  }

  @Test func listsEverySocketAndKeepsPaneIdsApart() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let runner = FakeCommandRunner { request in
      guard request.executable == TmuxConformance.tmux else {
        return request.executable == "/bin/ps" ? .ok("20003 1 -zsh\n") : home.respondCommon(request)
      }
      return .ok("%3\t20003\ts\t0\t0\t0\t80\t24\t0\t/Users/example/plain\tt\n")
    }
    let source = TmuxConformance.makeSource(
      home: home, runner: runner, sockets: ["/tmp/tmux-501/default", "/tmp/tmux-501/work"]
    )
    let sessions = try await source.discover()
    #expect(sessions.map(\.id) == ["tmux:default:%3", "tmux:work:%3"])
    try await source.send(key: .enter, sessionID: "tmux:work:%3")
    let keys = runner.requests.filter { TmuxConformance.verb($0) == "send-keys" }
    #expect(keys.map(\.arguments) == [["-S", "/tmp/tmux-501/work", "send-keys", "-t", "%3", "Enter"]])
  }

  /// tmux's default pane title is `gethostname()` ("MacBook-Pro-5.local"), which can differ in case from the other
  /// names this Mac answers to ("macbook-pro-5.local"), so the comparison ignores case (recorded 2026-11-28). The
  /// title comes from `gethostname()` as tmux's does: Foundation's `hostName` asks reverse DNS, which can answer
  /// with another name (a tailnet name, say), and the source never asks it (TAM-207).
  @Test func theDefaultHostNameTitleIsIgnoredInAnyCase() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let host = try #require(LocalHostNames.system.hostName()).uppercased()
    let runner = FakeCommandRunner { request in
      guard request.executable == TmuxConformance.tmux else {
        return request.executable == "/bin/ps" ? .ok("20003 1 -zsh\n") : home.respondCommon(request)
      }
      return .ok("%3\t20003\ts\t0\t0\t0\t80\t24\t0\t/Users/example/plain\t\(host)\n")
    }
    let source = TmuxConformance.makeSource(home: home, runner: runner, sockets: [TmuxConformance.socket])
    let sessions = try await source.discover()
    #expect(sessions.map(\.title) == ["plain"])
  }
}
