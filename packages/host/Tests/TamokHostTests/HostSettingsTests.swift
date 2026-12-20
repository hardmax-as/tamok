import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Host settings from the phone (TAM-50): the allow-list, refusals, the audit, live apply and restart, all
/// over the real WebSocket against a temp data directory and a temp HOME (never the real ones).
@Suite(.timeLimit(.minutes(5)))
struct HostSettingsTests {
  // MARK: config.json

  @Test func writingKeepsEveryOtherKeyAndTrimsTheHostName() throws {
    let directory = try makeTempDirectory()
    let original = #"""
    {"port": 47801, "apnsTeamId": "TEAM", "allowedTailscaleLogins": ["me@github"],
     "njunis": {"port": 41999, "tokenPath": "/tmp/t"}, "somethingNew": {"a": [1, 2]}}
    """#
    try Data(original.utf8).write(to: directory.appending(path: "config.json"))
    try HostSettingsFile.write([
      SettingChange(key: HostSettingKey.pushDone, value: .bool(true)),
      SettingChange(key: HostSettingKey.njunisEnabled, value: .bool(true)),
      SettingChange(key: HostSettingKey.hostName, value: .string("  Studio Mac \n")),
    ], directory: directory)
    let object = try #require(try JSONTest.object(Data(contentsOf: directory.appending(path: "config.json"))))
    #expect(object["port"] as? Int == 47801)
    #expect(object["apnsTeamId"] as? String == "TEAM")
    #expect(object["allowedTailscaleLogins"] as? [String] == ["me@github"])
    #expect((object["somethingNew"] as? [String: Any])?["a"] as? [Int] == [1, 2])
    let njunis = try #require(object["njunis"] as? [String: Any])
    #expect(njunis["port"] as? Int == 41999 && njunis["tokenPath"] as? String == "/tmp/t")
    #expect(njunis["enabled"] as? Bool == true)
    #expect(object["pushDone"] as? Bool == true)
    #expect(object["hostName"] as? String == "Studio Mac")
    let loaded = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    #expect(loaded.port == 47801 && loaded.pushDone && loaded.njunis?.port == 41999 && loaded.hostName == "Studio Mac")
  }

  @Test func onlyAllowListedKeysOfTheRightTypeAreAccepted() throws {
    let directory = try makeTempDirectory()
    let file = directory.appending(path: "config.json")
    try Data(#"{"port": 47801}"#.utf8).write(to: file)
    let before = try Data(contentsOf: file)
    let refused: [([SettingChange], HostSettingsFile.Refusal)] = [
      ([SettingChange(key: "port", value: .bool(true))], .unknownKey("port")),
      (
        [SettingChange(key: "allowedTailscaleLogins", value: .string("x"))],
        .unknownKey("allowedTailscaleLogins")
      ),
      ([SettingChange(key: "njunis.tokenPath", value: .string("/etc/passwd"))], .unknownKey("njunis.tokenPath")),
      ([SettingChange(key: HostSettingKey.pushDone, value: .string("yes"))], .wrongType(HostSettingKey.pushDone)),
      ([SettingChange(key: HostSettingKey.hostName, value: .bool(true))], .wrongType(HostSettingKey.hostName)),
      ([SettingChange(key: HostSettingKey.hostName, value: .string("  "))], .invalidHostName),
      ([SettingChange(key: HostSettingKey.hostName, value: .string("a\u{1B}[31mb"))], .invalidHostName),
      (
        [SettingChange(key: HostSettingKey.hostName, value: .string(String(repeating: "x", count: 65)))],
        .invalidHostName
      ),
      ([], .empty),
      // One bad key refuses the whole batch.
      (
        [
          SettingChange(key: HostSettingKey.pushDone, value: .bool(true)),
          SettingChange(key: "port", value: .bool(true)),
        ],
        .unknownKey("port")
      ),
    ]
    for (changes, refusal) in refused {
      #expect(throws: refusal) { try HostSettingsFile.write(changes, directory: directory) }
    }
    #expect(try Data(contentsOf: file) == before, "nothing was written")
  }

  // MARK: Over the WebSocket

  @Test func aClientReadsTheSettingsAndTheDetectedTools() async throws {
    let host = try await TestHost.start(njunisReachable: true)
    defer { Task { await host.stop() } }
    try FileManager.default.createDirectory(at: host.home.appending(path: ".claude"), withIntermediateDirectories: true)
    let (client, device) = try await connect(host)
    defer { client.close() }

    let settings = try await settingsRequest(client, .readSettings(requestId: "r1"))
    #expect(settings.hostName == HostConfig.defaultHostName(), "nothing saved yet: the default name")
    #expect(!settings.pushEnabled && settings.pushPreview && !settings.pushDone && !settings.pushLimits)
    #expect(settings.restartPending.isEmpty && !settings.canRestart)
    let states = Dictionary(uniqueKeysWithValues: settings.tools.map { ($0.id, $0.state) })
    #expect(states["claude-hooks"] == .available, "Claude Code is there, its hooks are not")
    #expect(states["codex-hooks"] == .notInstalled)
    #expect(states["fixture"] == .connected)
    #expect(states["tmux"] == .available && states["kitty"] == .needsOptIn)
    #expect(states["njunis"] == .off, "the daemon answers, the integration is off")
    #expect(settings.devices.map(\.id) == [device.deviceId])
    #expect(settings.devices.first?.isThisDevice == true)
    #expect(await host.runtime.audit.entries().isEmpty, "a read is not audited")
  }

  @Test func aSettingsWriteIsAuditedAndAppliedLive() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, device) = try await connect(host)
    defer { client.close() }

    try await client.send(.updateSettings(requestId: "w1", changes: [
      SettingChange(key: HostSettingKey.pushDone, value: .bool(true)),
      SettingChange(key: HostSettingKey.hostName, value: .string("Studio Mac")),
      SettingChange(key: HostSettingKey.njunisEnabled, value: .bool(true)),
    ]))
    var settings: HostSettings?
    var renamed = false
    let result = try await client.receive(timeout: .seconds(5)) { frame -> WireError?? in
      switch frame {
      case let .settings(value): settings = value
      case let .hostStatus(status) where status.hostName == "Studio Mac": renamed = true
      default: break
      }
      return frame.writeResult("w1")
    }
    #expect(result == nil)
    #expect(settings?.pushDone == true && settings?.hostName == "Studio Mac", "the settings come before the result")
    #expect(settings?.restartPending == [HostSettingKey.njunisEnabled], "Njunis needs a restart, the rest is live")
    if !renamed {
      _ = try await client.receive(timeout: .seconds(3)) { frame -> Bool? in
        guard case let .hostStatus(status) = frame, status.hostName == "Studio Mac" else { return nil }
        return true
      }
    }
    #expect(await host.runtime.settings?.live.hostName == "Studio Mac")
    #expect(await host.runtime.settings?.live.pushDone == true)

    let entry = try #require(await host.runtime.audit.entries().last)
    #expect(entry.kind == .updateSettings && entry.result == "ok" && entry.deviceId == device.deviceId)
    #expect(entry.detail == "pushDone=true,hostName,njunis.enabled=true", "keys and booleans, never the name")
    let loaded = try HostConfig.load(environment: ["TAMOK_DATA_DIR": host.runtime.config.dataDirectory.path])
    #expect(loaded.pushDone && loaded.hostName == "Studio Mac" && loaded.njunis != nil)

    // A new pairing reply carries the new name at once.
    #expect(try await host.pairDevice(name: "iPad").hostName == "Studio Mac")
  }

  @Test func anUnknownKeyIsRefusedAuditedAndNothingIsWritten() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connect(host)
    defer { client.close() }
    try await client.send(.updateSettings(requestId: "w2", changes: [
      SettingChange(key: HostSettingKey.pushDone, value: .bool(true)),
      SettingChange(key: "allowedTailscaleLogins", value: .string("attacker@github")),
    ]))
    let result = try await client.receive { $0.writeResult("w2") }
    #expect(result?.code == .notSupported)
    #expect(result?.message.contains("allowedTailscaleLogins") == true)
    let config = host.runtime.config.dataDirectory.appending(path: "config.json")
    #expect(!FileManager.default.fileExists(atPath: config.path))
    let entry = try #require(await host.runtime.audit.entries().last)
    #expect(entry.kind == .updateSettings && entry.result == "notSupported")
  }

  @Test func turningPushOnWithoutAnAPNsClientWaitsForARestart() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connect(host)
    defer { client.close() }
    let change = SettingChange(key: HostSettingKey.pushEnabled, value: .bool(true))
    let settings = try await settingsRequest(client, .updateSettings(requestId: "w3", changes: [change]))
    #expect(settings.pushEnabled)
    #expect(settings.restartPending == [HostSettingKey.pushEnabled])
    #expect(await host.runtime.settings?.live.pushEnabled == false)
  }

  @Test func pushSettingsReachARunningNotifierWithoutARestart() async throws {
    let (store, _) = try await PushFixtures.store()
    let clock = TestClock()
    let client = PushFixtures.client(FakePushTransport(), clock: clock)
    let notifier = PushNotifier(hostName: "old", sender: PushSender(devices: store, client: client), log: { _ in })
    var config = try HostConfig(dataDirectory: makeTempDirectory(), hostName: "old")
    config.pushEnabled = true
    let service = try HostSettingsService(
      config: config,
      environment: .init(home: makeTempDirectory(), executablePath: "/x/tamok-host"),
      registry: SessionRegistry(broker: PermissionBroker(timeout: .seconds(1))),
      devices: store,
      hostStatus: HostStatusSource(hostName: "old", power: { nil }),
      push: notifier
    )
    try await service.update([SettingChange(key: HostSettingKey.pushEnabled, value: .bool(false))])
    #expect(await notifier.enabled == false, "muted at once")
    #expect(await service.snapshot(deviceId: "x").restartPending.isEmpty)
    #expect(await notifier.sendTest(toDevice: "x")?.code == .notSupported)
    try await service.update([SettingChange(key: HostSettingKey.pushEnabled, value: .bool(true))])
    #expect(await notifier.enabled == true, "back on without a restart")
  }

  private func connect(_ host: TestHost) async throws -> (WSClient, PairResponse) {
    try await settingsClient(host)
  }
}

/// Hook install and uninstall, restart and devices from the phone (TAM-50), against a temp HOME.
@Suite(.timeLimit(.minutes(5)))
struct HostSettingsHookTests {
  @Test func aHookDryRunWritesNothingAndOnlyItsPlanIsApplied() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let settingsFile = try seedClaude(home: host.home)
    try FileManager.default.createDirectory(at: host.home.appending(path: ".codex"), withIntermediateDirectories: true)
    let original = try Data(contentsOf: settingsFile)
    let (client, _) = try await connect(host)
    defer { client.close() }

    try await client.send(.planHooks(requestId: "p1", action: .install))
    let plan = try await client.receive { frame -> HookPlan? in
      guard case let .hookPlan(plan) = frame else { return nil }
      return plan
    }
    #expect(try await client.receive { $0.writeResult("p1") } == nil)
    let claude = try #require(plan.files.first { $0.agent == "claude" })
    #expect(claude.path == "~/.claude/settings.json" && claude.change == .modify)
    #expect(claude.eventsAdded.contains("PermissionRequest") && claude.eventsRemoved.isEmpty)
    #expect(claude.backupPath?.hasPrefix("~/.claude/settings.json.tamok-backup-") == true)
    let codex = try #require(plan.files.first { $0.agent == "codex" })
    #expect(codex.path == "~/.codex/hooks.json" && codex.change == .create)
    #expect(try Data(contentsOf: settingsFile) == original, "a dry run writes nothing")
    #expect(!FileManager.default.fileExists(atPath: host.home.appending(path: ".codex/hooks.json").path))
    #expect(await host.runtime.audit.entries().isEmpty, "a dry run is not audited")

    let settings = try await request(client, .applyHooks(requestId: "a1", planId: plan.id))
    #expect(settings.tools.first { $0.id == "claude-hooks" }?.state == .connected)
    #expect(settings.tools.first { $0.id == "codex-hooks" }?.state == .connected)
    let written = try String(contentsOf: settingsFile, encoding: .utf8)
    #expect(written.contains("say done"), "the other tool's hook is kept")
    #expect(written.contains("hook claude PermissionRequest"))
    let backups = try FileManager.default.contentsOfDirectory(atPath: host.home.appending(path: ".claude").path)
      .filter { $0.hasPrefix("settings.json.tamok-backup-") }
    #expect(backups.count == 1)
    let codexHooks = try String(contentsOf: host.home.appending(path: ".codex/hooks.json"), encoding: .utf8)
    #expect(codexHooks.contains("hook codex PermissionRequest"))
    let entry = try #require(await host.runtime.audit.entries().last)
    #expect(entry.kind == .installHooks && entry.detail == "claude,codex" && entry.result == "ok")

    // A plan applies once.
    try await client.send(.applyHooks(requestId: "a2", planId: plan.id))
    #expect(try await client.receive { $0.writeResult("a2") }?.code == .stalePrompt)
  }

  @Test func aPlanIsRefusedWhenTheFileChangedAfterTheDryRun() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let settingsFile = try seedClaude(home: host.home)
    let (client, _) = try await connect(host)
    defer { client.close() }
    let plan = try await host.runtime.settings?.plan(.install)
    let edited = Data(#"{"model": "changed at the Mac"}"#.utf8)
    try edited.write(to: settingsFile)
    try await client.send(.applyHooks(requestId: "a3", planId: plan?.id ?? ""))
    #expect(try await client.receive { $0.writeResult("a3") }?.code == .stalePrompt)
    #expect(try Data(contentsOf: settingsFile) == edited, "the user's edit is not overwritten")
  }

  @Test func uninstallRemovesOnlyTamoksHooksAndIsAudited() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let settingsFile = try seedClaude(home: host.home)
    try ClaudeHookInstaller(
      settingsPath: settingsFile.path,
      executablePath: "/fixture/tamok-host",
      socketPath: "/fixture/h"
    ).install()
    let (client, _) = try await connect(host)
    defer { client.close() }
    let plan = try #require(try await host.runtime.settings?.plan(.uninstall))
    #expect(plan.files.map(\.agent) == ["claude"], "Codex is not on this Mac")
    #expect(plan.files.first?.eventsRemoved.contains("PermissionRequest") == true)
    let settings = try await request(client, .applyHooks(requestId: "u1", planId: plan.id))
    #expect(settings.tools.first { $0.id == "claude-hooks" }?.state == .available)
    let written = try String(contentsOf: settingsFile, encoding: .utf8)
    #expect(written.contains("say done") && !written.contains("hook claude "))
    #expect(await host.runtime.audit.entries().last?.kind == .uninstallHooks)
  }

  // MARK: Restart and devices

  @Test func restartRunsOnlyTheHostsOwnRestartAndIsAudited() async throws {
    let restarts = Mutex(0)
    let host = try await TestHost.start(settingsRestart: { restarts.withLock { $0 += 1 } })
    defer { Task { await host.stop() } }
    let (client, _) = try await connect(host)
    defer { client.close() }
    #expect(try await request(client, .readSettings(requestId: "r2")).canRestart)
    // A duplicate delivery and a second admitted request share the one scheduled restart.
    for requestId in ["x1", "x1", "x3"] {
      try await client.send(.restartHost(requestId: requestId))
      #expect(try await client.receive { $0.writeResult(requestId) } == nil)
    }
    try await eventually { restarts.withLock { $0 > 0 } }
    // Allow a second delayed callback, if there were one, to run.
    try await Task.sleep(for: HostSettingsService.restartDelay + .milliseconds(200))
    #expect(restarts.withLock { $0 } == 1)
    #expect(await host.runtime.audit.entries().last?.kind == .restartHost)
  }

  @Test func restartIsRefusedWhenNothingWouldStartTheHostAgain() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connect(host)
    defer { client.close() }
    try await client.send(.restartHost(requestId: "x2"))
    #expect(try await client.receive { $0.writeResult("x2") }?.code == .notSupported)
    #expect(await host.runtime.audit.entries().last?.result == "notSupported")
  }

  @Test func revokingADeviceUnpairsItAndIsAudited() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let other = try await host.pairDevice(name: "Old iPad")
    let (client, _) = try await connect(host)
    defer { client.close() }
    let settings = try await request(client, .revokeDevice(requestId: "d1", deviceId: other.deviceId))
    #expect(!settings.devices.contains { $0.id == other.deviceId })
    #expect(await !host.runtime.devices.contains(id: other.deviceId))
    let entry = try #require(await host.runtime.audit.entries().last)
    #expect(entry.kind == .revokeDevice && entry.detail == other.deviceId)
    try await client.send(.revokeDevice(requestId: "d2", deviceId: "no-such-device"))
    #expect(try await client.receive { $0.writeResult("d2") }?.code == .notSupported)
  }

  @Test func terminalToolsListRunningAndInstalledSourcesOnly() async {
    let probes = [
      SourceProbe(id: "zmx", name: "zmx sessions", isActive: { true }, make: { FixtureSource(id: "zmx") }),
      SourceProbe(
        id: "tmux", isActive: { false }, isInstalled: { true }, hint: "Start tmux.", make: { FixtureSource(id: "tmux") }
      ),
      // Running, but it refuses Tamok until a setting changes (TAM-51's `needsSetup`).
      SourceProbe(
        id: "kitty", check: { .needsSetup("Turn on allow_remote_control in kitty.conf.") }, isInstalled: { true },
        make: { FixtureSource(id: "kitty") }
      ),
      SourceProbe(id: "herdr", isActive: { false }, isInstalled: { false }, make: { FixtureSource(id: "herdr") }),
    ]
    let tools = await SourceRegistration.terminalTools(probes: probes, active: ["zmx"])
    #expect(tools.map(\.id) == ["zmx", "tmux", "kitty"])
    #expect(tools.map(\.state) == [.connected, .available, .needsOptIn])
    #expect(tools.first?.name == "zmx sessions" && tools.first?.hint == nil)
    #expect(tools.last?.hint == "Turn on allow_remote_control in kitty.conf.")
    #expect(SourceRegistration.runsUnderLaunchd(environment: ["XPC_SERVICE_NAME": "com.hardmax.tamok-host"]))
    #expect(!SourceRegistration.runsUnderLaunchd(environment: ["XPC_SERVICE_NAME": "0"]))
  }

  // MARK: Helpers

  private func connect(_ host: TestHost) async throws -> (WSClient, PairResponse) {
    try await settingsClient(host)
  }

  private func request(_ client: WSClient, _ frame: ClientFrame) async throws -> HostSettings {
    try await settingsRequest(client, frame)
  }

  /// `~/.claude/settings.json` with another tool's hook in the temp home.
  private func seedClaude(home: URL) throws -> URL {
    let claude = home.appending(path: ".claude")
    try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
    let file = claude.appending(path: "settings.json")
    try Data(#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#.utf8).write(to: file)
    return file
  }
}

/// Pairs, connects and waits for the snapshot.
func settingsClient(_ host: TestHost) async throws -> (WSClient, PairResponse) {
  let device = try await host.pairDevice()
  let client = host.connect(token: device.token)
  try await client.hello(deviceId: device.deviceId)
  _ = try await client.receive { frame -> Bool? in
    if case .snapshot = frame {
      return true
    }
    return nil
  }
  return (client, device)
}

/// Sends a settings frame and returns the `settings` it answers before a successful `writeResult`.
func settingsRequest(_ client: WSClient, _ frame: ClientFrame) async throws -> HostSettings {
  guard let requestId = frame.settingsRequestId else { throw TimeoutError() }
  try await client.send(frame)
  var latest: HostSettings?
  let result = try await client.receive(timeout: .seconds(5)) { frame -> WireError?? in
    if case let .settings(value) = frame {
      latest = value
    }
    return frame.writeResult(requestId)
  }
  guard result == nil, let latest else {
    Issue.record("expected settings and ok, got \(String(describing: result))")
    throw TimeoutError()
  }
  return latest
}
