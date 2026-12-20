import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Host settings in the app (TAM-50): untrusted frames are capped, the store forgets them on reset, and the
/// demo host answers every settings request the way a real host does.
@Suite(.timeLimit(.minutes(5)))
struct HostSettingsClientTests {
  static let now = Date(timeIntervalSince1970: 1_795_858_200)

  func live() async -> (HostStore, HostConnection) {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo-device", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    _ = await eventually { store.connection == .live }
    return (store, connection)
  }

  @Test func untrustedSettingsAreCappedAndUnknownPendingKeysDropped() {
    let store = HostStore()
    var settings = DemoScript.hostSettings(at: Self.now)
    settings.hostName = String(repeating: "n", count: 500)
    settings.restartPending = [HostSettingKey.njunisEnabled, "port"]
    settings.tools = (0 ..< 100).map {
      DetectedTool(
        id: "t\($0)",
        name: "tool",
        kind: .terminal,
        state: .available,
        hint: String(repeating: "h", count: 900)
      )
    }
    store.apply(.settings(settings), at: Self.now)
    let kept = store.hostSettings
    #expect(kept?.hostName.count == HostSettingKey.maxHostNameCharacters)
    #expect(kept?.restartPending == [HostSettingKey.njunisEnabled])
    #expect(kept?.tools.count == HostSettingsSanitizer.maxTools)
    #expect((kept?.tools.first?.hint?.count ?? 0) <= HostSettingsSanitizer.maxText)
    store.apply(.hookPlan(DemoScript.hookPlan(.install, settings: settings, now: Self.now)), at: Self.now)
    #expect(store.hookPlan != nil)
    store.reset()
    #expect(store.hostSettings == nil && store.hookPlan == nil)
  }

  @Test func localInventoryRequiresHostSupportAndClearsOnDisconnect() async throws {
    let (store, connection) = await live()
    #expect(await eventually { store.hostStatus?.localModelsVersion == 1 })
    #expect(store.localModels == nil)
    try await connection.readLocalModels()
    #expect(store.localModels?.count == 2)
    await connection.stop()
    #expect(store.hostStatus?.localModelsVersion == nil)
    #expect(store.localModels == nil)
    await #expect(throws: ConnectionError.server(WireError(
      code: .notSupported,
      message: "This host does not report local models."
    ))) {
      try await connection.readLocalModels()
    }
  }

  @Test func theDemoHostReadsAndSavesSettings() async throws {
    let (store, connection) = await live()
    try await connection.readSettings()
    #expect(store.hostSettings?.hostName == DemoProfile.laptop.hostName)
    #expect(store.hostSettings?.tools.first { $0.id == "njunis" }?.state == .notInstalled)
    try await connection.updateSettings([
      SettingChange(key: HostSettingKey.pushDone, value: .bool(true)),
      SettingChange(key: HostSettingKey.njunisEnabled, value: .bool(true)),
    ])
    #expect(store.hostSettings?.pushDone == true)
    #expect(store.hostSettings?.restartPending == [HostSettingKey.njunisEnabled])
    try await connection.restartHost()
    try await connection.readSettings()
    #expect(store.hostSettings?.restartPending == [])
    await #expect(throws: ConnectionError.self) {
      try await connection.updateSettings([SettingChange(key: "port", value: .bool(true))])
    }
    await connection.stop()
  }

  @Test func theDemoHostInstallsHooksOnlyFromItsPlan() async throws {
    let (store, connection) = await live()
    try await connection.readSettings()
    try await connection.planHooks(.install)
    let plan = try #require(store.hookPlan)
    #expect(plan.files.first { $0.agent == "codex" }?.change == .create)
    #expect(plan.files.first { $0.agent == "claude" }?.change == .unchanged)
    await #expect(throws: ConnectionError.self) { try await connection.applyHooks(planId: "other") }
    try await connection.planHooks(.install)
    try await connection.applyHooks(planId: store.hookPlan?.id ?? "")
    #expect(store.hostSettings?.tools.first { $0.id == "codex-hooks" }?.state == .connected)
    try await connection.revokeDevice("demo-ipad")
    #expect(store.hostSettings?.devices.map(\.id) == ["demo-device"])
    await connection.stop()
  }

  @Test func healthURLIsUnderTheHostsBase() throws {
    let endpoint = try HostEndpoint(userInput: "mac.tail0.ts.net:8443")
    #expect(endpoint.healthURL.absoluteString == "https://mac.tail0.ts.net:8443/v1/health")
  }
}
