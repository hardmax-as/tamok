import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// KittySource against a real kitty that the test starts with remote control turned on only for that
/// instance (`-o allow_remote_control=socket-only --listen-on unix:<temp>`, an empty config directory, no update
/// check) and terminates. kitty is a GUI app: a window shows for a few seconds. The user's kitty config is
/// never read or changed. Runs only with `TAMOK_KITTY_IT=1` and kitty installed:
///   TAMOK_KITTY_IT=1 swift test --filter KittyIntegrationTests
enum KittyIntegration {
  static let app = "/Applications/kitty.app/Contents/MacOS/kitty"
  static let wanted = ProcessInfo.processInfo.environment["TAMOK_KITTY_IT"] == "1"
    && FileManager.default.isExecutableFile(atPath: app)
}

@Suite(.timeLimit(.minutes(5)), .enabled(if: KittyIntegration.wanted), .serialized)
struct KittyIntegrationTests {
  @Test func findsTheSocketListsCapturesAndWritesEveryKey() async throws {
    let dir = try RealTerminal.scratch("kitty")
    for sub in ["config", "cache"] {
      try FileManager.default.createDirectory(atPath: "\(dir)/\(sub)", withIntermediateDirectories: true)
    }
    FileManager.default.createFile(atPath: "\(dir)/config/kitty.conf", contents: Data())
    let socket = dir + "/k"
    let (script, output) = try RealTerminal.recorder(in: dir)
    let kitty = Process()
    kitty.executableURL = URL(fileURLWithPath: KittyIntegration.app)
    kitty.arguments = [
      "-o", "allow_remote_control=socket-only", "--listen-on", "unix:\(socket)",
      "-o", "update_check_interval=0", "-o", "confirm_os_window_close=0", "--directory", dir, script, output,
    ]
    kitty.environment = ProcessInfo.processInfo.environment.merging([
      "KITTY_CONFIG_DIRECTORY": "\(dir)/config", "KITTY_CACHE_DIRECTORY": "\(dir)/cache",
    ]) { _, new in new }
    kitty.standardOutput = FileHandle.nullDevice
    kitty.standardError = FileHandle.nullDevice
    try kitty.run()
    defer {
      kitty.terminate()
      kitty.waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }

    let runner = ProcessCommandRunner()
    // The detection path: kitty's own process lists the socket as an open Unix socket.
    try await eventually(timeout: .seconds(10)) { await KittyProtocol.sockets(runner: runner).sockets.contains(socket) }
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = KittySource(
      configuration: .init(sockets: { [socket] }, enterDelay: .milliseconds(50)),
      runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    let sessions = try await RealTerminal.sessions(source)
    let session = try #require(sessions.first)
    #expect(sessions.count == 1 && session.id == "kitty:k:1")
    try await Task.sleep(for: .milliseconds(300))
    try await RealTerminal.checkWrites(source, sessionID: session.id, output: output)
    #expect(try await source.screen(sessionID: session.id) != nil)
    // A window that does not exist is refused by kitty, and the refusal reaches the caller.
    await #expect(throws: (any Error).self) {
      try await source.send(key: .enter, sessionID: "kitty:k:999")
    }
  }
}
