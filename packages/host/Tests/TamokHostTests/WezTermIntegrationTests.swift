import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// WezTermSource against a real `wezterm-mux-server` that the test starts (no config file, its own `HOME`, so
/// its socket and runtime files stay in a temp directory) and terminates. It never touches the user's WezTerm.
/// Runs only with `TAMOK_WEZTERM_IT=1` and WezTerm installed:
///   TAMOK_WEZTERM_IT=1 swift test --filter WezTermIntegrationTests
enum WezTermIntegration {
  static let wanted = ProcessInfo.processInfo.environment["TAMOK_WEZTERM_IT"] == "1"
    && ExecutableLocator.find("wezterm") != nil && ExecutableLocator.find("wezterm-mux-server") != nil
}

@Suite(.timeLimit(.minutes(5)), .enabled(if: WezTermIntegration.wanted), .serialized)
struct WezTermIntegrationTests {
  @Test func listsCapturesAndWritesEveryKeyIntoAThrowawayMuxServer() async throws {
    let wezterm = try #require(ExecutableLocator.find("wezterm"))
    let server = try #require(ExecutableLocator.find("wezterm-mux-server"))
    let dir = try RealTerminal.scratch("wezterm")
    let home = dir + "/home"
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    let socket = WezTermParsers.runtimeDirectory(home: home) + "/sock"
    let (script, output) = try RealTerminal.recorder(in: dir)

    let runner = ProcessCommandRunner()
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = WezTermSource(
      configuration: .init(weztermPath: wezterm, sockets: { [socket] }, enterDelay: .milliseconds(50)),
      runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    // Not running yet: nothing listed, and `--no-auto-start` must not have started a server.
    #expect(try await source.discover().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: socket))

    let mux = Process()
    mux.executableURL = URL(fileURLWithPath: server)
    mux.arguments = ["-n", "--cwd", dir, script, output]
    mux.environment = ProcessInfo.processInfo.environment.merging(["HOME": home]) { _, new in new }
    mux.standardOutput = FileHandle.nullDevice
    mux.standardError = FileHandle.nullDevice
    try mux.run()
    defer {
      mux.terminate()
      mux.waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }

    let sessions = try await RealTerminal.sessions(source)
    let session = try #require(sessions.first)
    #expect(sessions.count == 1 && session.id == "wezterm:sock:0")
    try await Task.sleep(for: .milliseconds(300))
    try await RealTerminal.checkWrites(source, sessionID: session.id, output: output)
    #expect(try await source.screen(sessionID: session.id) != nil)
  }
}
