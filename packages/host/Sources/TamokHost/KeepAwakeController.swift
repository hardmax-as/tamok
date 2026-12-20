import Foundation
import Synchronization
import TamokProtocol
#if canImport(IOKit)
  import IOKit.pwr_mgt
#endif

/// System power-assertion backend (`TAM-243`). Production uses `IOPMPowerAssertionBackend`;
/// tests inject a deterministic fake so unit tests never hold real macOS power assertions.
public protocol PowerAssertionBackend: Sendable {
  /// Acquires a system sleep assertion with `reason`, returning its assertion ID on success.
  func acquire(reason: String) -> UInt32?
  /// Releases a previously acquired assertion ID.
  func release(id: UInt32)
}

/// macOS IOKit backend using `kIOPMAssertionTypePreventUserIdleSystemSleep`.
/// Allows the display to lock and sleep while keeping the CPU, network, Tailscale, and coding agents awake.
public struct IOPMPowerAssertionBackend: PowerAssertionBackend {
  public init() {}

  public func acquire(reason: String) -> UInt32? {
    #if canImport(IOKit)
      var assertionID: IOPMAssertionID = 0
      let result = IOPMAssertionCreateWithName(
        kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
        IOPMAssertionLevel(kIOPMAssertionLevelOn),
        reason as CFString,
        &assertionID
      )
      return result == kIOReturnSuccess ? assertionID : nil
    #else
      _ = reason
      return nil
    #endif
  }

  public func release(id: UInt32) {
    #if canImport(IOKit)
      IOPMAssertionRelease(id)
    #else
      _ = id
    #endif
  }
}

/// Thread-safe holder guaranteeing any active assertion ID is released on `deinit` as well as explicit shutdown.
private final class AssertionSlot: Sendable {
  private let backend: any PowerAssertionBackend
  private let activeID = Mutex<UInt32?>(nil)

  init(backend: any PowerAssertionBackend) {
    self.backend = backend
  }

  var isActive: Bool {
    activeID.withLock { $0 != nil }
  }

  @discardableResult
  func acquire(reason: String) -> Bool {
    if activeID.withLock({ $0 != nil }) {
      return true
    }
    guard let acquired = backend.acquire(reason: reason) else { return false }
    let duplicate: UInt32? = activeID.withLock { current in
      if current != nil {
        return acquired
      }
      current = acquired
      return nil
    }
    if let duplicate {
      backend.release(id: duplicate)
    }
    return true
  }

  @discardableResult
  func release() -> Bool {
    let existing: UInt32? = activeID.withLock { current in
      let old = current
      current = nil
      return old
    }
    guard let existing else { return false }
    backend.release(id: existing)
    return true
  }

  deinit {
    _ = release()
  }
}

/// Manages opt-in macOS system sleep prevention while coding agents work (`TAM-243`).
/// Always releases any active assertion on `shutdown()` and `deinit`.
public actor KeepAwakeController {
  public static let assertionReason = "Tamok host keeping Mac awake while coding agents work"
  public static let defaultReleaseDebounce: Duration = .seconds(15)

  private let slot: AssertionSlot
  private let clock: any Clock<Duration>
  private let releaseDebounce: Duration
  private let onActiveChange: @Sendable (Bool) async -> Void

  public private(set) var mode: KeepAwakeMode
  public private(set) var workingSessionCount = 0
  private var states: [String: SessionState] = [:]
  private var releaseTask: Task<Void, Never>?
  private var subscriptionTask: Task<Void, Never>?
  private var subscription: (registry: SessionRegistry, id: UUID)?
  private var lastReportedActive: Bool?
  private var isShutDown = false

  public var isActive: Bool {
    slot.isActive
  }

  public init(
    mode: KeepAwakeMode = .off,
    backend: any PowerAssertionBackend = IOPMPowerAssertionBackend(),
    releaseDebounce: Duration = KeepAwakeController.defaultReleaseDebounce,
    clock: any Clock<Duration> = .continuous,
    onActiveChange: @escaping @Sendable (Bool) async -> Void = { _ in }
  ) {
    self.mode = mode
    slot = AssertionSlot(backend: backend)
    self.releaseDebounce = releaseDebounce
    self.clock = clock
    self.onActiveChange = onActiveChange
  }

  /// Subscribes to `registry` and reconciles the initial Keep Awake state.
  public func start(registry: SessionRegistry) async {
    guard !isShutDown, subscriptionTask == nil else { return }
    let connection = await registry.connect(lastSeq: nil)
    guard !isShutDown else {
      await registry.disconnect(connection.id)
      return
    }
    subscription = (registry, connection.id)
    for frame in connection.initial {
      await handle(frame)
    }
    await reconcile()
    guard !isShutDown else { return }
    let stream = connection.stream
    subscriptionTask = Task { [weak self] in
      for await frame in stream {
        await self?.handle(frame)
      }
    }
  }

  /// Updates the mode live (from Settings or local CLI) and reconciles immediately.
  public func setMode(_ mode: KeepAwakeMode) async {
    guard !isShutDown else { return }
    self.mode = mode
    await reconcile()
  }

  /// Sets the observed working session count directly (used by unit tests).
  public func setWorkingSessionCount(_ count: Int) async {
    guard !isShutDown else { return }
    workingSessionCount = max(0, count)
    await reconcile()
  }

  /// Stops watching the registry, cancels any pending release debounce, and releases any active assertion.
  public func shutdown() async {
    isShutDown = true
    subscriptionTask?.cancel()
    subscriptionTask = nil
    releaseTask?.cancel()
    releaseTask = nil
    _ = slot.release()
    if let subscription {
      self.subscription = nil
      await subscription.registry.disconnect(subscription.id)
    }
    _ = slot.release()
    await reportActiveState()
  }

  func handle(_ frame: ServerFrame) async {
    guard !isShutDown else { return }
    switch frame {
    case let .snapshot(_, sessions):
      states = Dictionary(sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { $1 })
      workingSessionCount = states.values.count { $0 == .working }
      await reconcile()
    case let .sessionUpdated(_, session):
      states[session.id] = session.state
      workingSessionCount = states.values.count { $0 == .working }
      await reconcile()
    case let .sessionRemoved(_, id):
      states.removeValue(forKey: id)
      workingSessionCount = states.values.count { $0 == .working }
      await reconcile()
    default:
      break
    }
  }

  private func reconcile() async {
    guard !isShutDown else { return }
    switch mode {
    case .off:
      releaseTask?.cancel()
      releaseTask = nil
      _ = slot.release()
      await reportActiveState()
    case .always:
      releaseTask?.cancel()
      releaseTask = nil
      _ = slot.acquire(reason: Self.assertionReason)
      await reportActiveState()
    case .whileWorking:
      if workingSessionCount > 0 {
        releaseTask?.cancel()
        releaseTask = nil
        _ = slot.acquire(reason: Self.assertionReason)
        await reportActiveState()
      } else if !slot.isActive {
        releaseTask?.cancel()
        releaseTask = nil
        await reportActiveState()
      } else if releaseDebounce <= .zero {
        releaseTask?.cancel()
        releaseTask = nil
        _ = slot.release()
        await reportActiveState()
      } else if releaseTask == nil {
        let delay = releaseDebounce
        let clock = clock
        releaseTask = Task { [weak self] in
          do {
            try await clock.sleep(for: delay)
          } catch {
            return
          }
          await self?.finishDebouncedRelease()
        }
      }
    }
  }

  private func finishDebouncedRelease() async {
    releaseTask = nil
    guard !isShutDown, mode == .whileWorking, workingSessionCount == 0 else { return }
    _ = slot.release()
    await reportActiveState()
  }

  private func reportActiveState() async {
    let active = slot.isActive
    guard lastReportedActive != active else { return }
    lastReportedActive = active
    await onActiveChange(active)
  }
}
