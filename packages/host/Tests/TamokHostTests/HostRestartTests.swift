import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// A restart from the phone runs only for an admitted request, once, after its reply (TAM-50). The
/// injected counter stays at zero for every refused request.
@Suite(.timeLimit(.minutes(1)))
struct HostRestartTests {
  @Test func refusedRestartRequestsNeverRestart() async throws {
    let restarts = Mutex(0)
    let host = try await TestHost.start(settingsRestart: { restarts.withLock { $0 += 1 } })
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }

    // Rate-limited: five settings writes spend the window.
    for index in 0 ..< 5 {
      try await client.send(.revokeDevice(requestId: "spend\(index)", deviceId: "no-such-device"))
      #expect(try await client.receive { $0.writeResult("spend\(index)") }?.code == .notSupported)
    }
    try await client.send(.restartHost(requestId: "limited"))
    #expect(try await client.receive { $0.writeResult("limited") }?.code == .rateLimited)

    // Revoked: a device unpaired before its request is cut off and restarts nothing.
    let (revoked, revokedDevice) = try await settingsClient(host)
    defer { revoked.close() }
    try #require(try await host.runtime.devices.revoke(id: revokedDevice.deviceId))
    try? await revoked.send(.restartHost(requestId: "revoked"))
    await revoked.expectServerClose { frame in
      #expect(frame.writeResult("revoked") == nil)
    }

    try await Task.sleep(for: HostSettingsService.restartDelay + .milliseconds(200))
    #expect(restarts.withLock { $0 } == 0)
  }

  @Test func aRestartWhoseIntentCannotBeAuditedNeverRuns() async throws {
    let restarts = Mutex(0)
    let host = try await TestHost.start(settingsRestart: { restarts.withLock { $0 += 1 } })
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    try FileManager.default.createDirectory(at: host.runtime.audit.url, withIntermediateDirectories: true)
    try await client.send(.restartHost(requestId: "unaudited"))
    #expect(try await client.receive { $0.writeResult("unaudited") } == .some(AuditLog.unavailable))
    try await Task.sleep(for: HostSettingsService.restartDelay + .milliseconds(200))
    #expect(restarts.withLock { $0 } == 0)
  }

  @Test func anAdmittedRestartIsDroppedWhenItsDeviceIsUnpairedFirst() async throws {
    let restarts = Mutex(0)
    let host = try await TestHost.start(settingsRestart: { restarts.withLock { $0 += 1 } })
    defer { Task { await host.stop() } }
    let settings = try #require(host.runtime.settings)
    let device = try await host.pairDevice()
    try await settings.scheduleRestart(requestedBy: device.deviceId, after: .milliseconds(300))
    try #require(try await host.runtime.devices.revoke(id: device.deviceId))
    try await Task.sleep(for: .milliseconds(600))
    #expect(restarts.withLock { $0 } == 0)
    // The dropped restart does not block a later admitted one.
    let other = try await host.pairDevice(name: "Other")
    try await settings.scheduleRestart(requestedBy: other.deviceId, after: .milliseconds(10))
    try await eventually { restarts.withLock { $0 == 1 } }
  }
}
