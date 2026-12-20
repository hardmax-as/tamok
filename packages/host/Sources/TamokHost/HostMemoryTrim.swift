#if canImport(Darwin)
  import Darwin
#endif
import Foundation

/// Asks the allocator to give free pages back to the system while the host has nothing to do.
///
/// Startup work (discovery, repository scans, decoding settings) frees memory that malloc can keep as dirty pages. The
/// host calls `malloc_zone_pressure_relief` once, a few seconds after it starts listening, and again a few seconds
/// after the last client disconnects, at most once per `Timing.minimumInterval`. Each request starts one sleeping
/// task, so an idle host with no clients adds no timer and no wakeup. A client connecting before a pending trim runs
/// cancels that trim.
///
/// On macOS 27.2 the default zone released 0 bytes this way in every measurement, also in a plain C program that had
/// just freed hundreds of MiB (docs/versions/2026-12-16-host-event-loops-and-malloc-relief.md). What keeps the idle
/// host small there is `MallocSpaceEfficient=1` in its LaunchAgent; the trims cost one call each where a zone has
/// nothing to give back. On Linux the relief function is a no-op.
public actor HostMemoryTrim {
  public struct Timing: Sendable {
    /// From listening to the first trim, so the first discovery pass and repository scan have finished.
    public var startupDelay: Duration
    /// From the last client disconnecting to the trim.
    public var idleDelay: Duration
    /// The shortest time between two trims.
    public var minimumInterval: Duration

    public static let standard = Timing(
      startupDelay: .seconds(4), idleDelay: .seconds(5), minimumInterval: .seconds(60)
    )

    public init(startupDelay: Duration, idleDelay: Duration, minimumInterval: Duration) {
      self.startupDelay = startupDelay
      self.idleDelay = idleDelay
      self.minimumInterval = minimumInterval
    }
  }

  /// Environment variables that tune the host's own allocator (set in its LaunchAgent) and that no process the host
  /// starts may inherit: user shells, coding agents, compilers and `git` keep the system's defaults. Matches what
  /// Tamok Workspace removes from its terminals' environment.
  public static let hostOnlyAllocatorVariables = ["MallocSpaceEfficient"]

  private let timing: Timing
  private let elapsed: @Sendable () -> Duration
  private let sleep: @Sendable (Duration) async throws -> Void
  private let relieve: @Sendable () -> Int
  private var lastTrim: Duration?
  private var startupTask: Task<Void, Never>?
  private var idleTask: Task<Void, Never>?
  private var idleGeneration = 0
  private var stopped = false
  /// How many times the allocator was asked to give pages back (tests).
  private(set) var trims = 0

  public init(
    timing: Timing = .standard,
    clock: some Clock<Duration> = ContinuousClock(),
    relieve: @escaping @Sendable () -> Int = HostMemoryTrim.relieveSystemAllocator
  ) {
    let start = clock.now
    self.timing = timing
    elapsed = { start.duration(to: clock.now) }
    sleep = { try await clock.sleep(for: $0) }
    self.relieve = relieve
  }

  /// The server is listening: trims once after `Timing.startupDelay`, whether or not a client has connected by then.
  /// Later calls do nothing.
  public func serverStarted() {
    guard !stopped, startupTask == nil else { return }
    let delay = timing.startupDelay
    startupTask = Task { [sleep] in
      guard await (try? sleep(delay)) != nil else { return }
      self.trim()
    }
  }

  /// The number of connected clients changed. At zero a trim follows after `Timing.idleDelay`, or once
  /// `Timing.minimumInterval` has passed since the last one; above zero a pending trim is cancelled.
  public func clientsChanged(_ count: Int) {
    guard count == 0 else {
      cancelIdleTrim()
      return
    }
    guard !stopped, idleTask == nil else { return }
    var delay = timing.idleDelay
    if let lastTrim {
      delay = max(delay, lastTrim + timing.minimumInterval - elapsed())
    }
    idleGeneration += 1
    let generation = idleGeneration
    idleTask = Task { [sleep] in
      guard await (try? sleep(delay)) != nil else { return }
      self.idleTrimDue(generation)
    }
  }

  /// Cancels any pending trim; none starts after this.
  public func stop() {
    stopped = true
    startupTask?.cancel()
    cancelIdleTrim()
  }

  private func cancelIdleTrim() {
    idleTask?.cancel()
    idleTask = nil
    idleGeneration += 1
  }

  /// Only the idle trim scheduled last may run: one that finished sleeping just as a client connected is stale.
  private func idleTrimDue(_ generation: Int) {
    guard generation == idleGeneration else { return }
    idleTask = nil
    trim()
  }

  private func trim() {
    guard !stopped, !Task.isCancelled else { return }
    let now = elapsed()
    if let lastTrim, now - lastTrim < timing.minimumInterval {
      return
    }
    lastTrim = now
    trims += 1
    _ = relieve()
  }

  /// Returns free pages in every malloc zone to the system; the number of bytes released. Safe to call at any time
  /// and from any thread: it changes no allocation that is in use.
  @Sendable public static func relieveSystemAllocator() -> Int {
    #if canImport(Darwin)
      Int(malloc_zone_pressure_relief(nil, 0))
    #else
      0
    #endif
  }

  /// Removes `hostOnlyAllocatorVariables` from this process's environment, so that every child process, whether it
  /// inherits the environment or extends `ProcessInfo.processInfo.environment`, starts without them. The allocator
  /// read them when the process started, so the host keeps their effect. Call it at the start of `main`, before
  /// other threads exist: `unsetenv` is not safe while another thread reads the environment.
  public static func removeHostOnlyAllocatorVariables() {
    for name in hostOnlyAllocatorVariables where getenv(name) != nil {
      unsetenv(name)
    }
  }
}
