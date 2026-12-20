import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// TmuxSource against a real tmux, on a throwaway server with its own socket that the test starts and kills.
/// It never touches the user's tmux servers. Runs only with `TAMOK_TMUX_IT=1` and tmux installed:
///   TAMOK_TMUX_IT=1 swift test --filter TmuxIntegrationTests
enum TmuxIntegration {
  static let wanted = ProcessInfo.processInfo.environment["TAMOK_TMUX_IT"] == "1"
    && ExecutableLocator.find("tmux") != nil
}

@Suite(.timeLimit(.minutes(5)), .enabled(if: TmuxIntegration.wanted))
struct TmuxIntegrationTests {
  @Test func listsCapturesAndPastesIntoAThrowawayServer() async throws {
    let tmux = try #require(ExecutableLocator.find("tmux"))
    let dir = "/tmp/tamok-tmux-it-\(getpid())"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let socket = dir + "/s"
    let runner = ProcessCommandRunner()
    // `cat` echoes what it reads, so the screen shows what was pasted.
    let start = try await runner.run(CommandRequest(
      tmux, ["-S", socket, "-f", "/dev/null", "new-session", "-d", "-s", "tamok-it", "-x", "80", "-y", "24", "cat"]
    ))
    #expect(start.status == 0)
    defer {
      let kill = Process()
      kill.executableURL = URL(fileURLWithPath: tmux)
      kill.arguments = ["-S", socket, "kill-server"]
      try? kill.run()
      kill.waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }
    let empty = URL(fileURLWithPath: dir).appending(path: "home")
    let source = TmuxSource(
      configuration: .init(tmuxPath: tmux, sockets: { [socket] }, enterDelay: .milliseconds(50)),
      runner: runner,
      claude: ClaudeCodeEnricher(configuration: .init(baseDirectory: empty, claudeExecutable: nil), runner: runner),
      codex: CodexEnricher(configuration: .init(baseDirectory: empty)),
      worktrees: WorktreeResolver(runner: runner)
    )
    let sessions = try await source.discover()
    let session = try #require(sessions.first)
    #expect(sessions.count == 1 && session.id.hasPrefix("tmux:s:%"))
    try await source.send(text: "hello from tamok", sessionID: session.id)
    try await source.paste(text: "second line", sessionID: session.id)
    try await eventually {
      let screen = try await source.screen(sessionID: session.id)?.vt ?? ""
      return screen.contains("hello from tamok") && screen.contains("second line")
    }
  }

  /// Every write the phone can make, checked byte for byte in a pane that runs a raw recorder (TAM-51).
  @Test func everyWriteReachesTheProgramAsCanonicalBytes() async throws {
    let tmux = try #require(ExecutableLocator.find("tmux"))
    let dir = try RealTerminal.scratch("tmux")
    let socket = dir + "/s"
    let (script, output) = try RealTerminal.recorder(in: dir)
    defer {
      _ = try? Process.run(URL(fileURLWithPath: tmux), arguments: ["-S", socket, "kill-server"]).waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }
    let start = try await RealTerminal.run(
      tmux, ["-S", socket, "-f", "/dev/null", "new-session", "-d", "-s", "rec", "-x", "80", "-y", "24", script, output]
    )
    #expect(start.status == 0)
    let runner = ProcessCommandRunner()
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = TmuxSource(
      configuration: .init(tmuxPath: tmux, sockets: { [socket] }, enterDelay: .milliseconds(50)),
      runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    let session = try #require(try await source.discover().first)
    // Give the recorder time to switch the tty to raw mode before the first write.
    try await Task.sleep(for: .milliseconds(300))
    try await RealTerminal.checkWrites(source, sessionID: session.id, output: output)
  }

  /// OSC 7501 through a real control client (TAM-37): `capture-pane -e` drops it, `%output` carries it. The pane
  /// prints a report with each terminator; the follower must see both, and the pane must not be resized.
  @Test func aControlClientSeesProgramStatusThatCapturePaneDrops() async throws {
    let tmux = try #require(ExecutableLocator.find("tmux"))
    let dir = try RealTerminal.scratch("tmux-osc")
    let socket = dir + "/s"
    let script = dir + "/emit.sh"
    try """
    #!/bin/sh
    sleep 1
    printf '\\033]7501;state=working:app=tamok-it:msg=V29ya2luZw==\\033\\\\'
    sleep 1
    printf '\\033]7501;state=blocked:kind=question:app=tamok-it\\007'
    sleep 30
    """.write(toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    defer {
      _ = try? Process.run(URL(fileURLWithPath: tmux), arguments: ["-S", socket, "kill-server"]).waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }
    let start = try await RealTerminal.run(
      tmux, ["-S", socket, "-f", "/dev/null", "new-session", "-d", "-s", "osc", "-x", "90", "-y", "20", script]
    )
    #expect(start.status == 0)
    let follower = TmuxControlFollower(tmuxPath: tmux)
    defer { Task { await follower.stop() } }
    await follower.follow([TmuxFollowTarget(socket: socket, session: "osc")])
    let runner = ProcessCommandRunner()
    let panes = try await runner.run(CommandRequest(
      tmux,
      ["-S", socket, "list-panes", "-a", "-F", TmuxParsers.listFormat]
    ))
    let pane = try #require(TmuxParsers.panes(panes.stdoutString).first)
    try await eventually(timeout: .seconds(6)) {
      await follower.summary(socket: socket, pane: pane.paneId)?.activity == "Working"
    }
    try await eventually(timeout: .seconds(6)) {
      await follower.summary(socket: socket, pane: pane.paneId)?.state == .needsYou(reason: .question)
    }
    let capture = try await runner.run(CommandRequest(
      tmux,
      ["-S", socket, "capture-pane", "-p", "-e", "-t", pane.paneId]
    ))
    #expect(!capture.stdoutString.contains("7501"))
    let after = try await runner.run(CommandRequest(
      tmux,
      ["-S", socket, "list-panes", "-a", "-F", TmuxParsers.listFormat]
    ))
    #expect(TmuxParsers.panes(after.stdoutString).first?.columns == 90)
  }
}
