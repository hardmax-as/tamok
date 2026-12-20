import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TmuxLaunchModelTests {
  @Test(arguments: [true, false], [true, false])
  func configuredStartWaitsForItsOwnAgent(replacePane: Bool, showShell: Bool) async throws {
    let home = try AgentHome.make(claudeTranscript: "{}\n")
    defer { home.cleanup() }
    let processes = LockedValue("20001 1 -zsh")
    let panePID = LockedValue(20001)
    let runner = Self.runner(home: home, processes: processes, panePID: panePID)
    let source = TmuxConformance.makeSource(
      home: home, runner: runner, sockets: [TmuxConformance.socket], includeShellSessions: showShell
    )
    let launch = try AgentLaunch(
      cwd: AgentHome.claudeCwd, agent: .claude, brief: "", settings: .init(model: "opus", effort: "high"),
      options: [.init(name: "opus", efforts: ["high"])]
    )
    let id = try await source.start(launch, targetId: TmuxConformance.socket)
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let shell = await registry.session(id)
    #expect(shell?.agent == (showShell ? "shell" : nil))
    #expect(shell?.model == nil)
    if let shell {
      await registry.rememberLaunchModel(launch.settings, agent: launch.agent, session: shell)
    }
    if replacePane {
      panePID.value = 20002
    }
    processes.value = "\(panePID.value) 1 -zsh\n30001 \(panePID.value) claude"
    await registry.refreshAll()
    let identified = try #require(await registry.session(id))
    await registry.rememberLaunchModel(launch.settings, agent: launch.agent, session: identified)
    #expect(identified.agentSessionID == AgentHome.sessionID)
    #expect(await registry.session(id)?.model == (replacePane ? nil : SessionModel(name: "opus", effort: "high")))
    let slug = ClaudeParsers.projectSlug(cwd: AgentHome.claudeCwd)
    let path = "claude/projects/\(slug)/\(AgentHome.sessionID).jsonl"
    _ = try home.temp.write(path, Fixture.text("real/claude/model-effort.jsonl"))
    await registry.refreshAll()
    #expect(await registry.session(id)?.model?.observedAt != nil)
    _ = try home.temp.write(path, "{}\n")
    await registry.refreshAll()
    #expect(await registry.session(id)?.model == nil)
  }

  @Test(arguments: [
    CommandResult(status: 1, stdout: Data()),
    CommandResult(status: 0, stdout: Data(), truncated: true),
    CommandResult.ok(""),
  ])
  func onlyACompleteListingCanForgetAMissingPane(result: CommandResult) async throws {
    let home = try AgentHome.make(claudeTranscript: "{}\n")
    defer { home.cleanup() }
    let listing = LockedValue<CommandResult?>(nil)
    let runner = Self.runner(
      home: home, processes: LockedValue("20001 1 -zsh\n30001 20001 claude"),
      panePID: LockedValue(20001), listing: listing
    )
    let source = TmuxConformance.makeSource(home: home, runner: runner, sockets: [TmuxConformance.socket])
    let launch = try AgentLaunch(
      cwd: AgentHome.claudeCwd, agent: .claude, brief: "", settings: .init(model: "opus", effort: "high"),
      options: [.init(name: "opus", efforts: ["high"])]
    )
    _ = try await source.start(launch, targetId: TmuxConformance.socket)
    let model = SessionModel(name: "opus", effort: "high")
    #expect(try await source.discover().first?.model == model)
    listing.value = result
    #expect(try await source.discover().isEmpty)
    listing.value = nil
    let pane = try #require(try await source.discover().first)
    #expect(pane.model == (result.status == 0 && !result.truncated ? nil : model))
  }

  @Test(
    arguments: [CommandResult(status: 1, stdout: Data()), CommandResult(status: 0, stdout: Data(), truncated: true)],
    [true, false]
  )
  func incompleteProcessScanPreservesOnlyTheSamePane(result: CommandResult, replacePane: Bool) async throws {
    let home = try AgentHome.make(claudeTranscript: "{}\n")
    defer { home.cleanup() }
    let inspection = LockedValue<CommandResult?>(nil)
    let panePID = LockedValue(20001)
    let processes = LockedValue("20001 1 -zsh\n30001 20001 claude")
    let source = TmuxConformance.makeSource(
      home: home, runner: Self.runner(home: home, processes: processes, panePID: panePID, inspection: inspection),
      sockets: [TmuxConformance.socket]
    )
    let launch = try AgentLaunch(
      cwd: AgentHome.claudeCwd, agent: .claude, brief: "", settings: .init(model: "opus", effort: "high"),
      options: [.init(name: "opus", efforts: ["high"])]
    )
    _ = try await source.start(launch, targetId: TmuxConformance.socket)
    let model = SessionModel(name: "opus", effort: "high")
    #expect(try await source.discover().first?.model == model)
    inspection.value = result
    if replacePane {
      panePID.value = 20002
    }
    #expect(try await source.discover().first?.model == nil)
    // Restore even the old PID to catch a stale launch that survived a known pane replacement.
    inspection.value = nil
    panePID.value = 20001
    #expect(try await source.discover().first?.model == (replacePane ? nil : model))
    processes.value = "20001 1 -zsh"
    _ = try await source.discover()
    processes.value += "\n30001 20001 claude"
    #expect(try await source.discover().first?.model == nil)
  }

  private static func runner(
    home: AgentHome, processes: LockedValue<String>, panePID: LockedValue<Int>,
    listing: LockedValue<CommandResult?> = LockedValue(nil), inspection: LockedValue<CommandResult?> = LockedValue(nil)
  ) -> FakeCommandRunner {
    FakeCommandRunner { request in
      if request.executable == TmuxConformance.tmux {
        switch TmuxConformance.verb(request) {
        case "new-window":
          return request.arguments.contains("#{pane_id}\t#{pane_pid}") ? .ok("%0\t20001") : .ok("%0")
        case "list-panes":
          return listing.value ?? .ok("%0\t\(panePID.value)\twork\t0\t0\t0\t80\t24\t0\t/tmp\tterminal")
        default: return .ok("")
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return inspection.value ?? .ok(processes.value)
      }
      return home.respondCommon(request)
    }
  }
}
