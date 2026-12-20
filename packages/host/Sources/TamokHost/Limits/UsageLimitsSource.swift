import Foundation
import TamokProtocol

/// A connection's view of the usage limits: the current value (nil before the first read) and every change.
public struct UsageLimitsSubscription: Sendable {
  public let id: UUID
  public let current: UsageLimits?
  public let stream: AsyncStream<UsageLimits>
}

/// Reads the usage limits every `pollInterval` while any subscriber, push limit alert, or enabled quota-guarded
/// automation needs fresh readings, and backs off to `idlePollInterval` when idle; each reading also goes to
/// `onReading` (the opt-in limit pushes). An empty update clears previously published windows.
public actor UsageLimitsSource {
  public typealias Reader = @Sendable (Date) async -> UsageLimits
  public static let defaultIdlePollInterval: Duration = .seconds(300)

  private let client: NjunisClient?
  private let read: Reader
  private let pollInterval: Duration
  private let idlePollInterval: Duration
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private var subscribers: [UUID: AsyncStream<UsageLimits>.Continuation] = [:]
  private var samplesByWindow: [String: [UsageWindow.Sample]] = [:]
  private var pollTask: Task<Void, Never>?
  private var sleepTask: Task<Void, Never>?
  private var onReading: (@Sendable (UsageLimits) async -> Void)?
  private var needsActivePolling: (@Sendable () async -> Bool)?
  public private(set) var latest: UsageLimits?

  public init(
    client: NjunisClient? = nil,
    pollInterval: Duration = .seconds(60),
    idlePollInterval: Duration = UsageLimitsSource.defaultIdlePollInterval,
    clock: any Clock<Duration> = .continuous,
    now: @escaping @Sendable () -> Date = { Date() },
    read: @escaping Reader
  ) {
    self.client = client
    self.read = read
    self.pollInterval = pollInterval
    self.idlePollInterval = max(pollInterval, idlePollInterval)
    self.clock = clock
    self.now = now
  }

  /// The real files (`UsageLimitsReader`), official `agy usage --json` CLI (`GeminiUsageReader`),
  /// and passive running OpenCode V2 loopback service (`OpenCodeUsageReader`), read-only.
  public static func files(
    client: NjunisClient? = nil,
    configuration: UsageLimitsReader.Configuration = .init(),
    gemini: GeminiUsageReader? = GeminiUsageReader(),
    opencode: OpenCodeUsageReader? = OpenCodeUsageReader()
  ) -> UsageLimitsSource {
    let reader = UsageLimitsReader(configuration: configuration)
    return UsageLimitsSource(client: client) { await reader.read(now: $0, gemini: gemini, opencode: opencode) }
  }

  /// Called with every reading, in order. Set before `start()`.
  public func setOnReading(_ handler: @escaping @Sendable (UsageLimits) async -> Void) {
    onReading = handler
  }

  /// Returns true when background host features (limit push alerts or enabled quota-guarded automations)
  /// require the active `pollInterval` even with no live client subscribers. Set before `start()`.
  public func setNeedsActivePolling(_ check: @escaping @Sendable () async -> Bool) {
    needsActivePolling = check
  }

  /// Wakes an idle sleep immediately so newly connected clients or enabled alerts refresh without delay.
  public func wakePolling() {
    sleepTask?.cancel()
    sleepTask = nil
  }

  public func start() {
    guard pollTask == nil else { return }
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        await poll()
        await sleepUntilNextPoll()
      }
    }
  }

  public func stop() {
    sleepTask?.cancel()
    sleepTask = nil
    pollTask?.cancel()
    pollTask = nil
    subscribers.values.forEach { $0.finish() }
    subscribers.removeAll()
  }

  public func subscribe() -> UsageLimitsSubscription {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: UsageLimits.self, bufferingPolicy: .bufferingNewest(2))
    let wasIdle = subscribers.isEmpty
    subscribers[id] = continuation
    if wasIdle {
      wakePolling()
    }
    return UsageLimitsSubscription(id: id, current: latest, stream: stream)
  }

  public func unsubscribe(_ id: UUID) {
    subscribers.removeValue(forKey: id)?.finish()
  }

  private func sleepUntilNextPoll() async {
    guard !Task.isCancelled else { return }
    let active: Bool = if !subscribers.isEmpty {
      true
    } else if let needsActivePolling {
      await needsActivePolling()
    } else {
      false
    }
    guard !Task.isCancelled else { return }
    let duration = (active || !subscribers.isEmpty) ? pollInterval : idlePollInterval
    let activeClock = clock
    let waiter = Task<Void, Never> {
      _ = try? await activeClock.sleep(for: duration)
    }
    sleepTask = waiter
    await withTaskCancellationHandler {
      await waiter.value
    } onCancel: {
      waiter.cancel()
    }
    if sleepTask == waiter {
      sleepTask = nil
    }
  }

  public func poll() async {
    let instant = now()
    var usage: NjunisPlanUsage?
    if let client, await (try? client.apiVersion()) == 1 {
      usage = try? await client.planUsage(now: instant)
    }
    let sampledAt = now()
    var next = await read(sampledAt)
    if let usage {
      next.windows = usage.merging(next.windows, at: sampledAt)
    }
    let windows = Set(next.windows.prefix(40).map(\.id))
    samplesByWindow = samplesByWindow.filter { windows.contains($0.key) }
    for index in next.windows.indices.prefix(40) {
      let window = next.windows[index]
      let at = window.capturedAt ?? sampledAt
      var samples = (samplesByWindow[window.id] ?? []).filter { Calendar.current.isDate($0.at, inSameDayAs: sampledAt) }
      if let percent = window.percentUsed, Calendar.current.isDate(at, inSameDayAs: sampledAt),
         at > (samples.last?.at ?? .distantPast)
      {
        if let last = samples.last,
           floor(last.at.timeIntervalSince1970 / 900) == floor(at.timeIntervalSince1970 / 900)
        {
          samples.removeLast()
        }
        samples.append(.init(at: at, percent: percent))
      }
      samplesByWindow[window.id] = Array(samples.suffix(100))
      next.windows[index].history = samples.count > 1 ? samplesByWindow[window.id] : nil
    }
    await onReading?(next)
    guard next.windows != (latest?.windows ?? []) else { return }
    latest = next
    for continuation in subscribers.values {
      continuation.yield(next)
    }
  }
}

/// Sends the usage-limit pushes `UsageLimitAlerts` decides on, through the existing push sender.
/// Built whenever push is on; sends only while `enabled` (`HostConfig.pushLimits`, changeable from the phone).
public actor UsageLimitNotifier {
  private var hostName: String
  private let sender: PushSender
  private var pushPreview: Bool
  /// `pushLimits` and push both on (TAM-50: changed from the phone without a restart). Off still evaluates
  /// the windows, so turning it on does not fire stale crossings.
  public private(set) var enabled: Bool
  private let now: @Sendable () -> Date
  private let log: @Sendable (String) -> Void
  private var alerts = UsageLimitAlerts()

  public init(
    hostName: String,
    sender: PushSender,
    pushPreview: Bool = true,
    enabled: Bool = true,
    now: @escaping @Sendable () -> Date = { Date() },
    log: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
  ) {
    self.hostName = hostName
    self.sender = sender
    self.pushPreview = pushPreview
    self.enabled = enabled
    self.now = now
    self.log = log
  }

  /// Settings changed on the phone (TAM-50).
  public func configure(hostName: String, pushPreview: Bool, enabled: Bool) {
    self.hostName = hostName
    self.pushPreview = pushPreview
    self.enabled = enabled
  }

  /// Returns the alerts it sent, for tests.
  @discardableResult
  public func handle(_ limits: UsageLimits) async -> Int {
    let time = now()
    let due = alerts.evaluate(limits.windows, now: time)
    guard enabled else { return 0 }
    for alert in due {
      guard let message = PushPayload.limitMessage(alert, hostName: hostName, now: time, preview: pushPreview) else {
        continue
      }
      let results = await sender.broadcast(message, collapseID: "limit-" + PushReference.forSession(alert.window.id))
      if !results.isEmpty {
        log("push (usage limit): " + results.map { "\($0.environment.rawValue) \($0.delivery.summary)" }
          .joined(separator: ", "))
      }
    }
    return due.count
  }
}
