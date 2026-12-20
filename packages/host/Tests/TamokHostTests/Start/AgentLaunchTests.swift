import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AgentLaunchTests {
  @Test func briefsStayOutOfArgumentsAndResumeIdsCannotBeOptions() throws {
    let brief = "-x\n'\"; $(touch /tmp/tamok-must-not-exist) `id` 🌲\n\n"
    let launch = try AgentLaunch(cwd: "/tmp", agent: .claude, brief: brief)
    #expect(launch.arguments == ["claude"])
    #expect(launch.brief == brief)
    let id = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    #expect(try AgentLaunch(cwd: "/tmp", agent: .codex, brief: brief, conversationId: id).arguments
      == ["codex", "resume", id])
    #expect(try AgentLaunch(cwd: "/tmp", agent: .claude, brief: brief, conversationId: id).arguments
      == ["claude", "--resume", id])
    #expect(try AgentLaunch(cwd: "/tmp", agent: .opencode, brief: brief).arguments == ["opencode"])
    #expect(throws: WireError.self) {
      try AgentLaunch(cwd: "/tmp", agent: .codex, brief: "", conversationId: "--last")
    }
    #expect(throws: WireError.self) {
      try AgentLaunch(
        cwd: "/tmp",
        agent: .claude,
        brief: String(repeating: "a", count: WireLimits.maxStartBriefBytes + 1)
      )
    }
    #expect(throws: WireError.self) { try AgentLaunch(cwd: "/tmp", agent: .claude, brief: "a\0b") }
  }

  @Test(arguments: [StartAgent.claude, .codex])
  func disposableAgentsReceiveSelectedFlagsButNoBrief(_ agent: StartAgent) async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let executable = dir.appending(path: agent.rawValue)
    let output = dir.appending(path: "argv")
    try "#!/bin/sh\nprintf '%s\\0' \"$@\" >> \"$OUT\"\n".write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let brief = "--model 'quoted' 🌲\n$(literal)\n\n"
    let model = agent == .claude ? "opus" : "gpt-6-sol"
    let settings = StartSettings(model: model, effort: "high")
    let options = StartModelCatalog().options(for: agent, fixtures: true)
    let launch = try AgentLaunch(cwd: dir.path, agent: agent, brief: brief, settings: settings, options: options)
    let launcher = try ShellStartLauncher(launch: launch, directory: dir)
    defer { launcher.cleanup() }
    let result = try await ProcessCommandRunner().run(CommandRequest(
      "/bin/sh", ["-c", launcher.command], timeout: .seconds(60), environment: ["PATH": dir.path, "OUT": output.path]
    ))
    let flags = agent == .claude ? ["--effort", "high"] : ["-c", "model_reasoning_effort=\"high\""]
    let expected = ["--model", model] + flags
    #expect(result.status == 0)
    #expect(try Data(contentsOf: output) == Data((expected.joined(separator: "\0") + "\0").utf8))
    #expect(!launch.argv.contains { $0.contains("literal") })
  }

  @Test func aPermissionModeAddsOnlyThatAgentsFlags() throws {
    let claude = try AgentLaunch(
      cwd: "/tmp", agent: .claude, brief: "", settings: StartSettings(permission: .acceptEdits), options: []
    )
    #expect(claude.arguments == ["claude", "--permission-mode", "acceptEdits"])
    let codex = try AgentLaunch(
      cwd: "/tmp", agent: .codex, brief: "", settings: StartSettings(permission: .readOnly), options: []
    )
    #expect(codex.arguments == ["codex", "--sandbox", "read-only", "--ask-for-approval", "on-request"])
    #expect(throws: WireError.self, "a Codex mode for Claude Code is refused") {
      try AgentLaunch(cwd: "/tmp", agent: .claude, brief: "", settings: StartSettings(permission: .readOnly))
    }
  }

  @Test func shellOnlyTerminalsDeliverExactArgumentsAndRemovePayload() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let output = dir.appending(path: "argv")
    let script = dir.appending(path: "record.sh")
    try "#!/bin/sh\nprintf '%s\\0' \"$@\" > \"$OUT\"\n".write(to: script, atomically: true, encoding: .utf8)
    let brief = "'\"; $(touch /tmp/nope)\n\n"
    var launch = try AgentLaunch(cwd: dir.path, agent: .claude, brief: brief)
    launch.executable = "/bin/sh"
    launch.arguments = [script.path, brief, "last\n"]
    let prepared = try ShellStartLauncher(launch: launch, directory: dir)
    #expect(!prepared.command.contains(brief))
    let result = try await ProcessCommandRunner().run(CommandRequest(
      "/bin/sh", ["-c", prepared.command], environment: ["OUT": output.path]
    ))
    #expect(result.status == 0)
    #expect(try Data(contentsOf: output) == Data((brief + "\0last\n\0").utf8))
    #expect(!FileManager.default.fileExists(atPath: prepared.directory.path))
  }
}
