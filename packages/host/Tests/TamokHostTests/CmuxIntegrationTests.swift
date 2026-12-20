import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// CmuxSource against the installed cmux app. The test starts cmux itself with the socket in `automation`
/// mode for that process only (`CMUX_SOCKET_MODE=automation` in its environment; the user's setting is not
/// changed), opens a workspace with a byte recorder, closes it again and terminates the app. It is skipped
/// when cmux is already running, so it never touches the user's instance. cmux is a GUI app: a window shows
/// for a few seconds. Runs only with `TAMOK_CMUX_IT=1`:
///   TAMOK_CMUX_IT=1 swift test --filter CmuxIntegrationTests
enum CmuxIntegration {
  static let app = "/Applications/cmux.app/Contents/MacOS/cmux"
  static let cli = "/Applications/cmux.app/Contents/Resources/bin/cmux"
  static let wanted = ProcessInfo.processInfo.environment["TAMOK_CMUX_IT"] == "1"
    && FileManager.default.isExecutableFile(atPath: app) && FileManager.default.isExecutableFile(atPath: cli)
}

@Suite(.timeLimit(.minutes(5)), .enabled(if: CmuxIntegration.wanted), .serialized)
struct CmuxIntegrationTests {
  @Test func listsCapturesAndWritesEveryKeyInAWorkspaceItOpened() async throws {
    let runner = ProcessCommandRunner()
    let statusReply = try await RealTerminal.run(CmuxIntegration.cli, ["socket-status", "--json"])
    let status = try #require(CmuxProtocol.status(fromJSON: statusReply.stdout))
    try #require(!UnixSocket.isListening(status.socketPath), "cmux is already running; not touching it")

    let dir = try RealTerminal.scratch("cmux")
    let (script, output) = try RealTerminal.recorder(in: dir)
    let app = Process()
    app.executableURL = URL(fileURLWithPath: CmuxIntegration.app)
    app.environment = ProcessInfo.processInfo.environment.merging(["CMUX_SOCKET_MODE": "automation"]) { _, new in new }
    app.standardOutput = FileHandle.nullDevice
    app.standardError = FileHandle.nullDevice
    try app.run()
    defer {
      app.terminate()
      app.waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }
    try await eventually(timeout: .seconds(20)) { UnixSocket.isListening(status.socketPath) }

    let opened = try await RealTerminal.run(CmuxIntegration.cli, [
      "new-workspace", "--name", "tamok-it", "--cwd", dir, "--command", "\(script) \(output)", "--focus", "false",
    ], environment: ["CMUX_QUIET": "1"])
    #expect(opened.status == 0)
    let workspace = opened.stdoutString.split(separator: " ").last.map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    defer {
      if let workspace {
        let close = Process()
        close.executableURL = URL(fileURLWithPath: CmuxIntegration.cli)
        close.arguments = ["close-workspace", "--workspace", workspace, "--force"]
        try? close.run()
        close.waitUntilExit()
      }
    }

    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = CmuxSource(
      configuration: .init(socket: status.socketPath, enterDelay: .milliseconds(50)),
      runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    let surfaceID = try #require(await Self.surface(of: workspace, socket: status.socketPath))
    var session: SessionSummary?
    for _ in 0 ..< 100 where session == nil {
      session = try await source.discover().first { $0.id == "cmux:\(surfaceID)" }
      try await Task.sleep(for: .milliseconds(100))
    }
    let recorder = try #require(session)
    try await Task.sleep(for: .milliseconds(500))
    try await RealTerminal.checkWrites(source, sessionID: recorder.id, output: output)
    #expect(try await source.screen(sessionID: recorder.id) != nil)
  }

  /// The surface of the workspace this test opened (cmux restores earlier workspaces at launch).
  static func surface(of workspace: String?, socket: String) async throws -> String? {
    let tree = try await CmuxProtocol.result(fromReply: CmuxSocketTransport().request(
      CmuxProtocol.request("system.tree", ["all": true]), socket: socket
    ))
    let windows = tree["windows"] as? [[String: Any]] ?? []
    let workspaces = windows.flatMap { $0["workspaces"] as? [[String: Any]] ?? [] }
    let ours = workspaces.first { $0["ref"] as? String == workspace } ?? [:]
    return CmuxProtocol.surfaces(["windows": [["workspaces": [ours]]]]).first?.id
  }
}
