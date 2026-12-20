import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WezTermParserTests {
  @Test func panesFromTheRecordedList() throws {
    let panes = try WezTermParsers.panes(Fixture.data("real/wezterm/list.json"))
    #expect(panes.map(\.paneId) == [0, 1, 2])
    #expect(panes.map(\.tty) == ["ttys050", "ttys058", "ttys060"])
    #expect(panes[1].cwd == AgentHome.claudeCwd)
    #expect(panes[0].title == "zsh")
    #expect(panes[0].columns == 80 && panes[0].rows == 24)
    #expect(WezTermParsers.panes(Data("[{\"pane_id\":-1}]".utf8)).isEmpty)
  }

  @Test func ttyNamesAndFileURLs() {
    #expect(TerminalRoots.ttyName("/dev/ttys012") == "ttys012")
    #expect(TerminalRoots.ttyName("ttys012") == "ttys012")
    #expect(TerminalRoots.ttyName("/dev/../etc") == nil)
    #expect(WezTermParsers.path(fromFileURL: "file:///private/tmp/a%20b") == "/private/tmp/a b")
    #expect(WezTermParsers.path(fromFileURL: "https://example.com/x") == nil)
  }

  /// The root of each tty is the process whose parent is not on it: the shell the terminal started.
  @Test func rootsPerTTY() {
    let roots = TerminalRoots.byTTY(PlainTerminalParsers.processes(WezTermConformance.processes))
    #expect(roots == ["ttys050": 20003, "ttys058": 20001, "ttys060": 20002])
  }

  @Test func onlyListeningSocketsCount() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    _ = try temp.write("gui-sock-123", "not a socket")
    #expect(WezTermParsers.listeningSockets(environment: [:], runtimeDirectory: temp.url.path).isEmpty)
  }
}

/// WezTermSource with a fake runner: the exact arguments. Nothing real is run.
@Suite(.timeLimit(.minutes(5)))
struct WezTermSourceTests {
  @Test func everyCallSaysNoAutoStartAndNamesItsSocket() async throws {
    let (world, runner) = try await WezTermConformance.runningWithRunner(screen: "screen")
    defer { world.cleanup() }
    _ = try await world.source.discover()
    _ = try await world.source.screen(sessionID: "wezterm:sock:1")
    try await world.source.send(text: "hello", sessionID: "wezterm:sock:1")
    let calls = runner.requests.filter { $0.executable == WezTermConformance.wezterm }
    #expect(!calls.isEmpty)
    #expect(calls.allSatisfy { Array($0.arguments.prefix(2)) == ["cli", "--no-auto-start"] })
    #expect(calls.allSatisfy { $0.environment["WEZTERM_UNIX_SOCKET"] == WezTermConformance.socket })
    #expect(calls.first?.arguments == ["cli", "--no-auto-start", "list", "--format", "json"])
    #expect(calls.contains { $0.arguments == ["cli", "--no-auto-start", "get-text", "--pane-id", "1", "--escapes"] })
    // The text goes through stdin, never an argument.
    let paste = try #require(calls.first { WezTermConformance.verb($0) == "send-text" })
    #expect(paste.arguments == ["cli", "--no-auto-start", "send-text", "--pane-id", "1"])
    #expect(paste.stdin == Data("hello".utf8))
  }
}
