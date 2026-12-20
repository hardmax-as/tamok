#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// A connection's view of the session resources: the latest sample, if any, and every later one.
public struct SessionResourceSubscription: Sendable {
  public let id: UUID
  public let current: SessionResources?
  public let stream: AsyncStream<SessionResources>
}

/// Samples CPU and memory of every session's process tree every `interval` (TAM-137) and fans the result out, the way
/// `HostStatusSource` does. It samples only while at least one connection subscribes, so a host without such a
/// client reads nothing. Each sample is one process table read and one `proc_pid_rusage` per process in a session
/// tree; nothing is signalled or changed.
public actor SessionResourceSource {
  /// Per session id, the processes whose subtrees count: `SessionRegistry.processRoots()`.
  public typealias Roots = @Sendable () async -> [String: [Int32]]

  /// The kernel reads, replaced in tests.
  struct Kernel {
    var table: @Sendable () -> [pid_t: ProcessNode] = { ProcessUsage.table() }
    var read: @Sendable (pid_t) -> ProcessReading = { ProcessUsage.read($0) }
    var ports: @Sendable (pid_t) -> [ListeningPort] = { ListeningPortScanner.listeningPorts(for: $0) }
  }

  private let roots: Roots
  private let interval: Duration
  private let kernel: Kernel
  private let now: @Sendable () -> Date
  private var sampler = ResourceSampler()
  private var subscribers: [UUID: AsyncStream<SessionResources>.Continuation] = [:]
  private var loop: Task<Void, Never>?
  public private(set) var latest: SessionResources?

  public init(interval: Duration = .seconds(5), roots: @escaping Roots) {
    self.init(interval: interval, kernel: Kernel(), now: { Date() }, roots: roots)
  }

  init(interval: Duration, kernel: Kernel, now: @escaping @Sendable () -> Date, roots: @escaping Roots) {
    self.interval = interval
    self.kernel = kernel
    self.now = now
    self.roots = roots
  }

  public func subscribe() -> SessionResourceSubscription {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(
      of: SessionResources.self, bufferingPolicy: .bufferingNewest(1)
    )
    subscribers[id] = continuation
    if loop == nil {
      loop = Task { [weak self] in await self?.run() }
    }
    return SessionResourceSubscription(id: id, current: latest, stream: stream)
  }

  public func unsubscribe(_ id: UUID) {
    subscribers.removeValue(forKey: id)?.finish()
    guard subscribers.isEmpty else { return }
    loop?.cancel()
    loop = nil
    // A later subscriber starts over, with no CPU figure computed across the pause.
    sampler = ResourceSampler()
    latest = nil
  }

  private func run() async {
    while !Task.isCancelled {
      await sampleOnce()
      try? await Task.sleep(for: interval)
    }
  }

  func sampleOnce() async {
    var sessionRoots = await roots()
    guard !Task.isCancelled else { return }
    if sessionRoots.count > SessionResources.maxSessions {
      let kept = sessionRoots.keys.sorted().prefix(SessionResources.maxSessions)
      sessionRoots = sessionRoots.filter { kept.contains($0.key) }
    }
    let date = now()
    let wall = UInt64(max(0, date.timeIntervalSince1970 * 1_000_000))
    let sessions = sampler.sample(
      table: kernel.table(), roots: sessionRoots, wall: wall, instant: .now, read: kernel.read, ports: kernel.ports
    )
    let value = SessionResources(asOf: date, sessions: sessions)
    latest = value
    for continuation in subscribers.values {
      continuation.yield(value)
    }
  }

  /// True when `port` is advertised by a live session's listening-port scan (matching `sessionId` when given).
  /// Refreshes on demand when idle or absent from the latest sample, and resets transient cache state when no
  /// subscriber is active so closed ports never remain authorized.
  func isAdvertising(port: Int, sessionId: String? = nil) async -> Bool {
    if !subscribers.isEmpty, matchesPort(latest, port: port, sessionId: sessionId) {
      return true
    }
    await sampleOnce()
    let allowed = matchesPort(latest, port: port, sessionId: sessionId)
    if subscribers.isEmpty {
      sampler = ResourceSampler()
      latest = nil
    }
    return allowed
  }

  private func matchesPort(_ resources: SessionResources?, port: Int, sessionId: String?) -> Bool {
    guard let sessions = resources?.sessions else { return false }
    if let sessionId {
      return sessions[sessionId]?.listeningPorts?.contains(where: { $0.port == port }) == true
    }
    return sessions.values.contains { $0.listeningPorts?.contains(where: { $0.port == port }) == true }
  }
}
