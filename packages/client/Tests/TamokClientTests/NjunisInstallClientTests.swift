import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Verified Njunis installation client frames, store sanitization, and DemoHost behavior (TAM-152).
@Suite(.timeLimit(.minutes(5)))
struct NjunisInstallClientTests {
  static let now = Date(timeIntervalSince1970: 1_795_708_800)

  @Test func sanitizerTruncatesProgressStringsAndStoreClearsOnReset() {
    let store = HostStore()
    let progress = NjunisInstallProgress(
      phase: .failed,
      appInstalled: false,
      daemonReachable: false,
      claudeHooksInstalled: false,
      integrationEnabled: false,
      version: String(repeating: "1", count: 200),
      message: String(repeating: "x", count: 500),
      updatedAt: Self.now
    )
    store.apply(.njunisInstallProgress(progress), at: Self.now)
    #expect(store.njunisInstallProgress?.version?.count == 64)
    #expect((store.njunisInstallProgress?.message?.count ?? 0) <= HostSettingsSanitizer.maxText)

    store.reset()
    #expect(store.njunisInstallProgress == nil)
  }

  @Test func demoHostAdvertisesInstallSupportAndConnectsOnExplicitTap() async throws {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo-device", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    _ = await eventually { store.connection == .live }
    defer { Task { await connection.stop() } }

    try await connection.readSettings()
    #expect(store.hostSettings?.njunisInstallSupported == true)
    #expect(store.hostSettings?.njunisEnabled == false)

    try await connection.readNjunisInstallStatus()
    #expect(store.njunisInstallProgress?.phase == .idle)

    try await connection.installNjunis()
    #expect(store.njunisInstallProgress?.phase == .connected)
    #expect(store.hostSettings?.njunisEnabled == true)
    #expect(store.hostSettings?.tools.first { $0.id == "njunis" }?.state == .connected)
  }
}
