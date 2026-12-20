import Foundation
@testable import TamokProtocol
import Testing

/// The Mac's own tools in the host settings. In their own file and fixture so other protocol additions do not touch
/// them.
@Suite(.timeLimit(.minutes(5)))
struct MachineToolsFixtureTests {
  static let settings = ServerFrame.settings(HostSettings(
    hostName: "Studio Mac", pushEnabled: true, pushDone: false, pushPreview: true, pushLimits: false,
    njunisEnabled: false, asOf: GoldenFixtureTests.sampleDate,
    machine: [
      DetectedTool(id: "tailscale", name: "Tailscale", kind: .network, state: .connected),
      DetectedTool(
        id: "gh", name: "GitHub CLI", kind: .developerTool, state: .off,
        hint: "Turn on GitHub lookups to see pull requests and CI."
      ),
      DetectedTool(id: "opencode", name: "OpenCode", kind: .agent, state: .notInstalled, hint: "Not found."),
    ]
  ))

  @Test func theSettingsMatchTheirFixture() throws {
    try GoldenFixture.assert(Self.settings, file: "server-settings-machine.v1.json")
  }

  @Test func olderHostsSendNoMachineToolsAndANewKindDecodesAsUnknown() throws {
    let older = Data("""
    {"hostName":"m","pushEnabled":true,"pushDone":false,"pushPreview":true,"pushLimits":false,"njunisEnabled":false,
     "restartPending":[],"canRestart":false,"tools":[],"devices":[],"asOf":"2026-11-27T16:00:00Z"}
    """.utf8)
    #expect(try WireCoding.decoder().decode(HostSettings.self, from: older).machine == nil)
    let future = Data(#"{"id":"x","name":"X","kind":"satellite","state":"connected"}"#.utf8)
    #expect(try WireCoding.decoder().decode(DetectedTool.self, from: future).kind == .unknown)
  }
}
