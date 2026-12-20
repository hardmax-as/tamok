import Foundation
@testable import TamokProtocol
import Testing

/// Permission modes for a new agent: only modes that keep approvals visible, each agent's own flags, and a host that
/// must list them before the app sends one.
@Suite(.timeLimit(.minutes(5)))
struct StartPermissionTests {
  @Test func eachAgentOffersOnlyModesThatStillAsk() {
    #expect(StartPermission.choices(for: .claude) == [.plan, .acceptEdits])
    #expect(StartPermission.choices(for: .codex) == [.readOnly, .workspaceWrite])
    #expect(StartPermission.choices(for: .opencode).isEmpty)
    let flags = StartPermission.allCases.flatMap(\.arguments)
    for skipped in ["bypassPermissions", "dontAsk", "auto", "danger-full-access", "never"] {
      #expect(!flags.contains(skipped), "\(skipped) is never offered")
    }
  }

  @Test func theFlagsFollowModelAndEffort() {
    let claude = StartSettings(model: "opus", effort: "high", permission: .plan)
    #expect(claude.arguments(for: .claude) == ["--model", "opus", "--effort", "high", "--permission-mode", "plan"])
    let codex = StartSettings(permission: .workspaceWrite)
    #expect(codex.arguments(for: .codex) == ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"])
  }

  @Test func aModeForAnotherAgentIsNotSupported() {
    #expect(StartSettings(permission: .plan).supported(for: .claude, by: []))
    #expect(!StartSettings(permission: .plan).supported(for: .codex, by: []))
    #expect(!StartSettings(permission: .readOnly).supported(for: .opencode, by: []))
  }

  @Test func olderPeersOmitTheModeAndItsListAndANewerModeFailsToDecode() throws {
    let older = Data(#"{"model":"opus"}"#.utf8)
    #expect(try WireCoding.decoder().decode(StartSettings.self, from: older).permission == nil)
    let options = Data(#"{"requestId":"r","repoId":"/x","path":"/x","targets":[],"conversations":[]}"#.utf8)
    #expect(try WireCoding.decoder().decode(StartOptions.self, from: options).permissionModes == nil)
    let encoded = try WireCoding.wireEncoder().encode(StartSettings(model: "opus"))
    #expect(String(bytes: encoded, encoding: .utf8)?.contains("permission") == false, "no mode, no key")
    #expect(throws: (any Error).self) {
      try WireCoding.decoder().decode(StartSettings.self, from: Data(#"{"permission":"yolo"}"#.utf8))
    }
  }

  /// Review 16: a mode travels only in its own frame, which a host from before permission modes cannot decode and so
  /// refuses. That host would read `startConfiguredSession` and start with the agent's default permissions.
  @Test func aPermissionStartHasItsOwnTagThatOlderHostsRefuse() throws {
    let frame = ClientFrame.startPermissionSession(
      requestId: "plan",
      request: StartSessionRequest(
        sourceId: "tmux", targetId: "/tmp/tmux-501/default",
        place: StartPlace(repoId: "/example/shop", path: "/example/shop"), agent: .claude, brief: "Plan the cart"
      ),
      settings: StartSettings(permission: .plan)
    )
    try GoldenFixture.assert(frame, file: "client-start-permission-session.v1.json")
    let encoded = try WireCoding.wireEncoder().encode(frame)
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "plan")
    enum OlderHostStart: Codable {
      case startSession(requestId: String, request: StartSessionRequest)
      case startConfiguredSession(requestId: String, request: StartSessionRequest, settings: StartSettings)
    }
    #expect(throws: DecodingError.self) { try WireCoding.decoder().decode(OlderHostStart.self, from: encoded) }
  }
}
