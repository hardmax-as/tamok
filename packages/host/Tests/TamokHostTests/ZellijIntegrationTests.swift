import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// ZellijSource against a real Zellij, on a throwaway background session with its own socket directory, config
/// directory and `HOME` (so the session cache stays out of the user's `~/Library/Caches`). It never touches the
/// user's sessions. Runs only with `TAMOK_ZELLIJ_IT=1` and Zellij installed:
///   TAMOK_ZELLIJ_IT=1 swift test --filter ZellijIntegrationTests
enum ZellijIntegration {
  static let wanted = ProcessInfo.processInfo.environment["TAMOK_ZELLIJ_IT"] == "1"
    && ExecutableLocator.find("zellij") != nil
}

@Suite(.timeLimit(.minutes(5)), .enabled(if: ZellijIntegration.wanted), .serialized)
struct ZellijIntegrationTests {
  @Test func listsCapturesAndWritesEveryKeyIntoAThrowawaySession() async throws {
    let zellij = try #require(ExecutableLocator.find("zellij"))
    let dir = try RealTerminal.scratch("zellij")
    for sub in ["sock", "config", "home"] {
      try FileManager.default.createDirectory(atPath: "\(dir)/\(sub)", withIntermediateDirectories: true)
    }
    FileManager.default.createFile(atPath: "\(dir)/config/config.kdl", contents: Data())
    let environment = [
      "ZELLIJ_SOCKET_DIR": "\(dir)/sock", "ZELLIJ_CONFIG_DIR": "\(dir)/config", "HOME": "\(dir)/home",
    ]
    let (script, output) = try RealTerminal.recorder(in: dir)
    let name = "tamok-it-\(getpid())"
    defer {
      let stop = Process()
      stop.executableURL = URL(fileURLWithPath: zellij)
      stop.arguments = ["kill-session", name]
      stop.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
      try? stop.run()
      stop.waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }
    let start = try await RealTerminal.run(
      zellij, ["attach", "--create-background", name, "--", script, output], environment: environment
    )
    #expect(start.status == 0)

    let runner = ProcessCommandRunner()
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = ZellijSource(
      configuration: .init(zellijPath: zellij, environment: environment, enterDelay: .milliseconds(50)),
      runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    let sessions = try await RealTerminal.sessions(source)
    let session = try #require(sessions.first)
    #expect(sessions.count == 1 && session.id == "zellij:\(name):terminal_0")
    #expect(session.capabilities.isSuperset(of: [.readScreen, .sendText, .sendKeys]))
    try await Task.sleep(for: .milliseconds(300))
    try await RealTerminal.checkWrites(source, sessionID: session.id, output: output)
    // The screen of a pane in raw mode is empty, but the capture itself must work.
    #expect(try await source.screen(sessionID: session.id) != nil)
  }
}
