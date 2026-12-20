import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .enabled(if: TmuxIntegration.wanted), .serialized)
struct TmuxStartIntegrationTests {
  @Test func startsWithExactBriefInANewWindow() async throws {
    let tool = try #require(ExecutableLocator.find("tmux"))
    let dir = try RealTerminal.scratch("start-tmux")
    let socket = dir + "/s"
    defer {
      _ = try? Process.run(URL(fileURLWithPath: tool), arguments: ["-S", socket, "kill-server"]).waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }
    let started = try await RealTerminal.run(
      tool,
      ["-S", socket, "-f", "/dev/null", "new-session", "-d", "-s", "start", "sleep", "60"]
    )
    #expect(started.status == 0)
    let runner = ProcessCommandRunner()
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = TmuxSource(
      configuration: .init(tmuxPath: tool, sockets: { [socket] }),
      runner: runner,
      claude: claude,
      codex: codex,
      worktrees: WorktreeResolver(runner: runner)
    )
    try await StartIntegration.check(source, target: socket, directory: dir)
  }
}

@Suite(.timeLimit(.minutes(5)), .enabled(if: ZellijIntegration.wanted), .serialized)
struct ZellijStartIntegrationTests {
  @Test func startsWithExactBriefInANewPane() async throws {
    let tool = try #require(ExecutableLocator.find("zellij"))
    let dir = try RealTerminal.scratch("start-zellij")
    for name in ["sock", "config", "home"] {
      try FileManager.default.createDirectory(atPath: dir + "/" + name, withIntermediateDirectories: true)
    }
    let env = ["ZELLIJ_SOCKET_DIR": dir + "/sock", "ZELLIJ_CONFIG_DIR": dir + "/config", "HOME": dir + "/home"]
    let name = "start-\(getpid())"
    defer {
      let stop = Process()
      stop.executableURL = URL(fileURLWithPath: tool)
      stop.arguments = ["kill-session", name]
      stop.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
      try? stop.run()
      stop.waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }
    #expect(try await RealTerminal.run(
      tool,
      ["attach", "--create-background", name, "--", "/bin/sleep", "60"],
      environment: env
    ).status == 0)
    let runner = ProcessCommandRunner()
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = ZellijSource(
      configuration: .init(zellijPath: tool, environment: env),
      runner: runner,
      claude: claude,
      codex: codex,
      worktrees: WorktreeResolver(runner: runner)
    )
    _ = try await RealTerminal.sessions(source)
    try await StartIntegration.check(source, target: name, directory: dir)
  }
}

@Suite(.timeLimit(.minutes(5)), .enabled(if: WezTermIntegration.wanted), .serialized)
struct WezTermStartIntegrationTests {
  @Test func startsWithExactBriefInANewTab() async throws {
    let tool = try #require(ExecutableLocator.find("wezterm"))
    let server = try #require(ExecutableLocator.find("wezterm-mux-server"))
    let dir = try RealTerminal.scratch("start-wezterm")
    let home = dir + "/home"
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    let socket = WezTermParsers.runtimeDirectory(home: home) + "/sock"
    let mux = Process()
    mux.executableURL = URL(fileURLWithPath: server)
    mux.arguments = ["-n", "--cwd", dir, "/bin/sleep", "60"]
    mux.environment = ProcessInfo.processInfo.environment.merging(["HOME": home]) { _, new in new }
    mux.standardOutput = FileHandle.nullDevice
    mux.standardError = FileHandle.nullDevice
    try mux.run()
    defer {
      mux.terminate()
      mux.waitUntilExit()
      try? FileManager.default.removeItem(atPath: dir)
    }
    let runner = ProcessCommandRunner()
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: dir, runner: runner)
    let source = WezTermSource(
      configuration: .init(weztermPath: tool, sockets: { [socket] }),
      runner: runner,
      claude: claude,
      codex: codex,
      worktrees: WorktreeResolver(runner: runner)
    )
    _ = try await RealTerminal.sessions(source)
    try await StartIntegration.check(source, target: socket, directory: dir)
  }
}

enum StartIntegration {
  static func check(_ source: any SessionSource, target: String, directory: String) async throws {
    let folder = directory + "/folder with spaces"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let script = directory + "/record.sh"
    let output = directory + "/received"
    try """
    #!/bin/sh
    output=$1
    shift
    printf '%s\\0' "$@" > "$output"
    pwd -P > "$output.cwd"
    exec /bin/sleep 60
    """.write(toFile: script, atomically: true, encoding: .utf8)
    // Launchers must pass hostile arguments through literally. A brief is never one of them (StartBriefTests).
    let brief = "--literal '\"; $(touch \(directory)/INJECTED) `id`\n🌲\n\n"
    var launch = try AgentLaunch(cwd: folder, agent: .codex, brief: "")
    launch.executable = "/bin/sh"
    launch.arguments = [script, output, brief]
    let id = try await source.start(launch, targetId: target)
    try await eventually(timeout: .seconds(20)) {
      (try? Data(contentsOf: URL(fileURLWithPath: output))) == Data((brief + "\0").utf8)
    }
    #expect(!FileManager.default.fileExists(atPath: directory + "/INJECTED"))
    let cwd = try String(contentsOfFile: output + ".cwd", encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    var expectedDirectory = stat()
    var actualDirectory = stat()
    #expect(lstat(folder, &expectedDirectory) == 0 && lstat(cwd, &actualDirectory) == 0)
    #expect(actualDirectory.st_dev == expectedDirectory.st_dev && actualDirectory.st_ino == expectedDirectory.st_ino)
    try await eventually(timeout: .seconds(10)) { try await source.discover().contains { $0.id == id } }
  }
}
