import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Deterministic unit tests for opt-in `KeepAwakeController` and host status wiring (`TAM-243`).
/// Never acquires a real macOS `IOPMAssertion`.
@Suite(.timeLimit(.minutes(5)))
struct KeepAwakeControllerTests {
  @Test func offModeNeverAcquiresAssertion() async {
    let backend = FakePowerBackend()
    let controller = KeepAwakeController(mode: .off, backend: backend, releaseDebounce: .zero)
    await controller.setWorkingSessionCount(3)
    #expect(await !controller.isActive)
    #expect(backend.snapshot.acquiredReasons.isEmpty)
    await controller.shutdown()
  }

  @Test func whileWorkingAcquiresIdempotentlyAndReleasesWhenIdle() async {
    let backend = FakePowerBackend()
    let changes = Mutex<[Bool]>([])
    let controller = KeepAwakeController(
      mode: .whileWorking,
      backend: backend,
      releaseDebounce: .zero,
      onActiveChange: { active in changes.withLock { $0.append(active) } }
    )

    await controller.setWorkingSessionCount(0)
    #expect(await !controller.isActive)
    #expect(backend.snapshot.acquiredReasons.isEmpty)

    await controller.setWorkingSessionCount(1)
    #expect(await controller.isActive)
    #expect(backend.snapshot.acquiredReasons == [KeepAwakeController.assertionReason])
    #expect(backend.snapshot.activeIDs.count == 1)

    // Additional working sessions must not acquire duplicate assertions.
    await controller.setWorkingSessionCount(3)
    #expect(backend.snapshot.acquiredReasons.count == 1)
    #expect(backend.snapshot.activeIDs.count == 1)

    await controller.setWorkingSessionCount(0)
    #expect(await !controller.isActive)
    #expect(backend.snapshot.activeIDs.isEmpty)
    #expect(backend.snapshot.releasedIDs.count == 1)
    #expect(changes.withLock { $0 } == [false, true, false])
  }

  @Test func whileWorkingDebounceAvoidsFlappingAndReleasesAfterIdleWindow() async throws {
    let backend = FakePowerBackend()
    let controller = KeepAwakeController(
      mode: .whileWorking,
      backend: backend,
      releaseDebounce: .milliseconds(400)
    )

    await controller.setWorkingSessionCount(1)
    #expect(await controller.isActive)

    // Brief drop to 0 followed by working again keeps the same assertion without releasing.
    await controller.setWorkingSessionCount(0)
    try await Task.sleep(for: .milliseconds(50))
    #expect(await controller.isActive)
    await controller.setWorkingSessionCount(1)
    try await Task.sleep(for: .milliseconds(450))
    #expect(await controller.isActive)
    #expect(backend.snapshot.acquiredReasons.count == 1)
    #expect(backend.snapshot.releasedIDs.isEmpty)

    // Staying idle past the debounce releases cleanly.
    await controller.setWorkingSessionCount(0)
    try await eventually { await !controller.isActive }
    #expect(backend.snapshot.activeIDs.isEmpty)
    #expect(backend.snapshot.releasedIDs.count == 1)
  }

  @Test func alwaysModeHoldsAssertionAndReleasesOnShutdownAndDeinit() async {
    let backend = FakePowerBackend()
    let controller = KeepAwakeController(mode: .always, backend: backend, releaseDebounce: .zero)
    await controller.setWorkingSessionCount(0)
    #expect(await controller.isActive)
    #expect(backend.snapshot.activeIDs.count == 1)

    await controller.shutdown()
    #expect(await !controller.isActive)
    #expect(backend.snapshot.activeIDs.isEmpty)
    #expect(backend.snapshot.releasedIDs.count == 1)

    // Deinit safety: dropping an active controller never leaks an assertion ID.
    let deinitBackend = FakePowerBackend()
    do {
      let ephemeral = KeepAwakeController(mode: .always, backend: deinitBackend, releaseDebounce: .zero)
      await ephemeral.setWorkingSessionCount(0)
      #expect(deinitBackend.snapshot.activeIDs.count == 1)
    }
    #expect(deinitBackend.snapshot.activeIDs.isEmpty)
    #expect(deinitBackend.snapshot.releasedIDs.count == 1)
  }

  @Test func settingsUpdatePersistsModeAppliesLiveAndUpdatesHostStatus() async throws {
    let directory = try makeTempDirectory()
    let home = try makeTempDirectory()
    let backend = FakePowerBackend()
    let config = HostConfig(port: 0, dataDirectory: directory, hostName: "Studio Mac")
    let runtime = try HostRuntime(
      config: config,
      settingsEnvironment: HostSettingsService.Environment(home: home, executablePath: "/fake/tamok-host"),
      powerAssertions: backend,
      keepAwakeDebounce: .zero
    )
    let fixture = FixtureSource()
    await runtime.register([fixture])
    await runtime.registry.start()
    await runtime.keepAwake.start(registry: runtime.registry)
    defer { Task { await runtime.shutdown() } }

    let settings = try #require(runtime.settings)
    #expect(await settings.snapshot(deviceId: "d1").keepAwakeMode == .off)
    #expect(await runtime.hostStatus.latest.keepAwakeActive == false)

    // Switch to .always via settings API: persists to config.json, applies live without restart.
    _ = try await settings.update([SettingChange(key: HostSettingKey.keepAwakeMode, value: .string("always"))])
    let afterAlways = await settings.snapshot(deviceId: "d1")
    #expect(afterAlways.keepAwakeMode == .always)
    #expect(afterAlways.restartPending.isEmpty)
    #expect(await runtime.hostStatus.latest.keepAwakeActive == true)
    #expect(backend.snapshot.activeIDs.count == 1)

    let reloaded = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    #expect(reloaded.keepAwakeMode == .always)

    // Shutdown (and SIGTERM stop path) releases the active assertion and clears hostStatus.
    await runtime.stop()
    #expect(backend.snapshot.activeIDs.isEmpty)
    #expect(await runtime.hostStatus.latest.keepAwakeActive == false)
  }

  @Test func postShutdownCallsNeverReacquireAssertion() async {
    let backend = FakePowerBackend()
    let controller = KeepAwakeController(mode: .whileWorking, backend: backend, releaseDebounce: .zero)
    await controller.setWorkingSessionCount(1)
    #expect(await controller.isActive)
    #expect(backend.snapshot.acquiredReasons.count == 1)

    await controller.shutdown()
    #expect(await !controller.isActive)
    #expect(backend.snapshot.activeIDs.isEmpty)

    let working = SessionSummary(
      id: "zmx:late", title: "late", agent: "claude", source: "zmx", cwd: nil,
      state: .working, statusSource: .hook, updatedAt: Date(timeIntervalSince1970: 0)
    )
    await controller.handle(.sessionUpdated(seq: 1, session: working))
    await controller.setMode(.always)
    await controller.setWorkingSessionCount(3)
    let registry = SessionRegistry()
    await controller.start(registry: registry)

    #expect(await !controller.isActive)
    #expect(backend.snapshot.activeIDs.isEmpty)
    #expect(backend.snapshot.acquiredReasons.count == 1)
  }
}

private final class FakePowerBackend: PowerAssertionBackend {
  struct State: Sendable {
    var nextID: UInt32 = 100
    var activeIDs: [UInt32] = []
    var acquiredReasons: [String] = []
    var releasedIDs: [UInt32] = []
  }

  let state = Mutex(State())

  func acquire(reason: String) -> UInt32? {
    state.withLock { current in
      current.nextID += 1
      let id = current.nextID
      current.activeIDs.append(id)
      current.acquiredReasons.append(reason)
      return id
    }
  }

  func release(id: UInt32) {
    state.withLock { current in
      current.activeIDs.removeAll { $0 == id }
      current.releasedIDs.append(id)
    }
  }

  var snapshot: State {
    state.withLock { $0 }
  }
}
