import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The Mac's own tools for onboarding: found by name, Tailscale asked only for its state, nothing started or changed.
@Suite(.timeLimit(.minutes(5)))
struct MachineToolsTests {
  private static let tailscale = "/fake/bin/tailscale"

  private func tools(
    installed: Set<String>, tailscale output: CommandResult? = nil, lookups: Bool? = true
  ) async -> (tools: [DetectedTool], runner: FakeCommandRunner) {
    let runner = FakeCommandRunner { request in request.executable == Self.tailscale ? output : nil }
    let machine = MachineTools(runner: runner) { name in installed.contains(name) ? "/fake/bin/\(name)" : nil }
    return await (machine.detect(githubLookups: lookups), runner)
  }

  private func status(_ state: String) -> CommandResult {
    .ok(#"{"Version":"1.104.4","BackendState":"\#(state)","Self":{"HostName":"mac"},"Peer":null}"#)
  }

  @Test func aMacWithEverythingRunningShowsEachAsConnected() async {
    let (tools, runner) = await tools(installed: ["tailscale", "gh", "opencode"], tailscale: status("Running"))
    #expect(tools.map(\.id) == ["tailscale", "gh", "opencode"])
    #expect(tools.map(\.kind) == [.network, .developerTool, .agent])
    #expect(tools.allSatisfy { $0.state == .connected && $0.hint == nil })
    #expect(runner.requests.map(\.arguments) == [["status", "--json", "--peers=false"]], "one read, no peers")
    #expect(runner.requests.first?.timeout == .seconds(3))
  }

  @Test func tailscaleSaysWhatToDoForEachState() async {
    let cases: [(CommandResult?, String)] = [
      (status("NeedsLogin"), "Sign in to Tailscale on this Mac."),
      (status("NeedsMachineAuth"), "Sign in to Tailscale on this Mac."),
      (status("Stopped"), "Tailscale is off. Turn it on in the menu bar."),
      (status("Starting"), "Tailscale is starting."),
      (CommandResult(status: 1, stdout: Data(), stderr: Data("failed to connect".utf8)), "does not answer"),
      (.ok("not json"), "does not answer"),
      (nil, "does not answer"),
    ]
    for (output, hint) in cases {
      let found = await tools(installed: ["tailscale"], tailscale: output).tools[0]
      #expect(found.state == .available)
      #expect(found.hint?.contains(hint) == true, "\(hint)")
    }
  }

  @Test func missingToolsAreNotInstalledWithAHintAndNothingRuns() async {
    let (tools, runner) = await tools(installed: [])
    #expect(tools.allSatisfy { $0.state == .notInstalled && $0.hint != nil })
    #expect(runner.requests.isEmpty)
  }

  @Test func theGitHubCLIIsOffWhileLookupsAreOff() async {
    let off = await tools(installed: ["gh"], lookups: false).tools[1]
    #expect(off.state == .off)
    #expect(off.hint == "Turn on GitHub lookups to see pull requests and CI.")
    #expect(await tools(installed: ["gh"], lookups: nil).tools[1].state == .connected, "no setting: just installed")
  }

  @Test func aFailedTailscaleRunNeverReadsAsConnected() async {
    var failed = status("Running")
    failed.status = 1
    let found = await tools(installed: ["tailscale"], tailscale: failed).tools[0]
    #expect(found.state == .available)
    #expect(found.hint == "Tailscale is installed but does not answer.")
    var cut = status("Running")
    cut.truncated = true
    #expect(await tools(installed: ["tailscale"], tailscale: cut).tools[0].state == .available)
  }

  @Test func eachToolIsFoundWhereItsFeatureLooks() throws {
    let path = try makeTempDirectory()
    let opencode = path.appending(path: "opencode")
    try Data("#!/bin/sh\n".utf8).write(to: opencode)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opencode.path)
    let environment = ["PATH": path.path]
    #expect(
      MachineTools.find("opencode", environment: environment) { _ in false } == opencode.path,
      "an OpenCode on the host's PATH alone is found, as a start finds it"
    )
    #expect(
      MachineTools.find("opencode", environment: environment) { _ in false }
        == StartModelCatalog.findExecutable(.opencode, environment: environment)
    )
    let local = NSHomeDirectory() + "/.local/bin/gh"
    #expect(
      MachineTools.find("gh", environment: environment) { $0 == local } == nil,
      "a gh the pull-request reader does not find is not shown as connected"
    )
    #expect(MachineTools
      .find("gh", environment: environment) { $0 == "/opt/homebrew/bin/gh" } == "/opt/homebrew/bin/gh")
  }

  @Test func onlyTheStateFieldIsRead() {
    #expect(MachineTools.backendState(Data(#"{"BackendState":"Running","Peer":{"x":{}}}"#.utf8)) == "Running")
    #expect(MachineTools.backendState(Data("[]".utf8)) == nil)
  }

  @Test func theSettingsCarryTheMachineToolsOnlyWhenTheHostLooksForThem() async throws {
    let directory = try makeTempDirectory()
    var environment = try HostSettingsService.Environment(home: makeTempDirectory(), executablePath: "/x/tamok-host")
    let make = { (environment: HostSettingsService.Environment) in
      try HostSettingsService(
        config: HostConfig(dataDirectory: directory, hostName: "mac"),
        environment: environment,
        registry: SessionRegistry(broker: PermissionBroker(timeout: .seconds(1))),
        devices: DeviceStore(directory: directory, previewKeys: FixturePreviewKeys()),
        hostStatus: HostStatusSource(hostName: "mac", power: { nil })
      )
    }
    #expect(try await make(environment).snapshot(deviceId: "x").machine == nil, "as older hosts")
    environment.machine = { _ in SourceRegistration.fixtureMachine }
    #expect(try await make(environment).snapshot(deviceId: "x").machine == SourceRegistration.fixtureMachine)
  }
}
