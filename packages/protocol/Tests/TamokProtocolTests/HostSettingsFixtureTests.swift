import Foundation
@testable import TamokProtocol
import Testing

/// Host settings from the phone (TAM-50): the client frames, the settings snapshot and the hook dry run.
/// In their own file and fixtures so other protocol additions do not touch them. Invented values.
@Suite(.timeLimit(.minutes(5)))
struct HostSettingsFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let clientFrames: [ClientFrame] = [
    .readSettings(requestId: "req-s1"),
    .updateSettings(requestId: "req-s2", changes: [
      SettingChange(key: HostSettingKey.pushDone, value: .bool(true)),
      SettingChange(key: HostSettingKey.hostName, value: .string("Studio Mac")),
    ]),
    .planHooks(requestId: "req-s3", action: .install),
    .applyHooks(requestId: "req-s4", planId: "plan-1"),
    .restartHost(requestId: "req-s5"),
    .revokeDevice(requestId: "req-s6", deviceId: "device-old"),
  ]

  static let settings = ServerFrame.settings(HostSettings(
    hostName: "Studio Mac",
    pushEnabled: true,
    pushDone: true,
    pushPreview: true,
    pushLimits: false,
    njunisEnabled: true,
    restartPending: [HostSettingKey.njunisEnabled],
    canRestart: true,
    tools: [
      DetectedTool(id: "claude-hooks", name: "Claude Code", kind: .agentHooks, state: .connected),
      DetectedTool(
        id: "codex-hooks", name: "Codex", kind: .agentHooks, state: .notInstalled,
        hint: "Install Tamok's hooks from here."
      ),
      DetectedTool(id: "zmx", name: "zmx", kind: .terminal, state: .connected),
      DetectedTool(
        id: "tmux", name: "tmux", kind: .terminal, state: .available, hint: "Start tmux and Tamok finds it."
      ),
      DetectedTool(
        id: "kitty", name: "kitty", kind: .terminal, state: .needsOptIn,
        hint: "Turn on allow_remote_control in kitty.conf."
      ),
      DetectedTool(id: "njunis", name: "Njunis", kind: .integration, state: .off),
    ],
    devices: [
      PairedDeviceInfo(id: "device-123", name: "iPhone", pairedAt: sampleDate, hasPush: true, isThisDevice: true),
      PairedDeviceInfo(
        id: "device-old", name: "Old iPad", pairedAt: sampleDate.addingTimeInterval(-86400 * 30),
        hasPush: false, isThisDevice: false
      ),
    ],
    asOf: sampleDate
  ))

  static let plan = ServerFrame.hookPlan(HookPlan(
    id: "plan-1",
    action: .install,
    files: [
      HookFileChange(
        agent: "claude",
        path: "~/.claude/settings.json",
        change: .modify,
        eventsAdded: ["PermissionRequest", "Notification", "Stop"],
        backupPath: "~/.claude/settings.json.tamok-backup-20261127-160000"
      ),
      HookFileChange(agent: "codex", path: "~/.codex/hooks.json", change: .create, eventsAdded: ["SessionStart"]),
    ],
    expiresAt: sampleDate.addingTimeInterval(300)
  ))

  @Test func clientSettingsFramesMatchGoldenFile() throws {
    try assertGolden(Self.clientFrames, file: "client-settings.v1.json")
  }

  @Test func settingsFrameMatchesGoldenFile() throws {
    try assertGolden(Self.settings, file: "server-settings.v1.json")
    #expect(Self.settings.seq == nil)
  }

  @Test func hookPlanFrameMatchesGoldenFile() throws {
    try assertGolden(Self.plan, file: "server-hook-plan.v1.json")
    #expect(Self.plan.seq == nil)
  }

  @Test func applyingAChangeTouchesOnlyAllowListedKeysOfTheRightType() {
    guard case var .settings(settings) = Self.settings else { return }
    let applied = settings.apply(SettingChange(key: HostSettingKey.pushLimits, value: .bool(true)))
    #expect(applied && settings.pushLimits)
    let unknown = settings.apply(SettingChange(key: "port", value: .string("1")))
    let wrongType = settings.apply(SettingChange(key: HostSettingKey.pushDone, value: .string("yes")))
    #expect(!unknown && !wrongType)
    #expect(settings.pushDone)
    #expect(settings.bool(HostSettingKey.njunisEnabled) == true)
    #expect(settings.bool(HostSettingKey.hostName) == nil)
  }

  @Test func pairingLinkRoundTripsAndRefusesAnythingElse() {
    let link = PairingLink(host: "https://mac.tail0.ts.net:8443", code: "ABCD2345")
    #expect(link.string == "tamok://pair?host=https://mac.tail0.ts.net:8443&code=ABCD2345")
    #expect(PairingLink(string: link.string) == link)
    #expect(PairingLink(string: "https://example.com/pair?host=x&code=y") == nil)
    #expect(PairingLink(string: "tamok://pair?host=x") == nil)
    #expect(PairingLink(string: "tamok://open?host=x&code=y") == nil)
    #expect(PairingLink(string: "tamok://pair?host=x&code=" + String(repeating: "A", count: 200)) == nil)
  }

  private func assertGolden<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: golden) == value)
    #expect(encoded == golden, "Encoded frame differs from \(file); re-record only for a deliberate protocol change")
  }
}
