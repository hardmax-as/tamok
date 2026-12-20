import Foundation
import TamokProtocol

/// A connection's view of today's figures: the current value and every later change.
public struct TodayStatsSubscription: Sendable {
  public let id: UUID
  public let current: TodayStats
  public let stream: AsyncStream<TodayStats>
}

/// Today's agent figures (TAM-49) from the registry's status transitions. Subscribes to the registry like
/// `PushNotifier`, feeds a `TodayLedger`, keeps it in `today.json` in the data directory (0600, keyed by
/// a hash of each session id) so a restart does not zero the day, and fans `TodayStats` out to clients:
/// on every change, and every `tickInterval` while an agent works.
public actor TodayTracker {
  public static let fileName = "today.json"
  static let maxFileBytes = 12 * 1024 * 1024

  private let fileURL: URL?
  private let calendar: Calendar
  private let tickInterval: Duration
  private let now: @Sendable () -> Date
  private var ledger: TodayLedger
  private struct Presence {
    var key: String
    var state: SessionState
  }

  private let archive: TodayArchive?
  private var archiveTask: Task<Void, Never>?
  private var pendingRecords: [UUID: Task<Void, Never>] = [:]
  private var states: [String: Presence] = [:]
  private var titles: [String: String] = [:]
  private var subscribers: [UUID: AsyncStream<TodayStats>.Continuation] = [:]
  private var task: Task<Void, Never>?
  private var tickTask: Task<Void, Never>?
  private var subscription: (registry: SessionRegistry, id: UUID)?

  /// `directory` nil keeps the day in memory only (tests).
  public init(
    directory: URL?,
    backfillFrom home: URL? = nil,
    calendar: Calendar = EarningsWindows.calendar(),
    tickInterval: Duration = .seconds(60),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    archive = home.map { TodayArchive(home: $0) }
    fileURL = directory?.appending(path: Self.fileName)
    self.calendar = calendar
    self.tickInterval = tickInterval
    self.now = now
    let time = now()
    let today = calendar.startOfDay(for: time)
    if let fileURL, let data = BoundedFile.whole(fileURL.path, maxBytes: Self.maxFileBytes),
       var saved = try? JSONDecoder().decode(TodayLedger.self, from: data), saved.dayStart <= time
    {
      saved.resumeAfterRestart()
      saved.roll(to: time, calendar: calendar)
      ledger = saved.dayStart == today ? saved : TodayLedger(dayStart: today)
    } else {
      ledger = TodayLedger(dayStart: today)
    }
  }

  // MARK: Lifecycle

  /// Subscribes to the registry. Call after `SessionRegistry.start()`.
  public func start(registry: SessionRegistry) async {
    guard task == nil else { return }
    let connection = await registry.connect(lastSeq: nil)
    subscription = (registry, connection.id)
    for frame in connection.initial {
      handle(frame)
    }
    if let archive {
      let day = ledger.dayStart
      archiveTask = Task {
        let scan = await archive.files(since: day)
        guard !Task.isCancelled else { return }
        if scan.incomplete {
          incorporate(.init(incomplete: true), for: day)
        }
        for file in scan.files {
          guard !Task.isCancelled else { break }
          let result = await archive.read(file)
          guard !Task.isCancelled else { break }
          incorporate(result, for: day)
        }
      }
    }
    let stream = connection.stream
    task = Task { [weak self] in
      for await frame in stream {
        await self?.handle(frame)
      }
    }
    let interval = tickInterval
    tickTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)
        await self?.tick()
      }
    }
  }

  public func stop() async {
    archiveTask?.cancel()
    pendingRecords.values.forEach { $0.cancel() }
    pendingRecords.removeAll()
    task?.cancel()
    tickTask?.cancel()
    task = nil
    tickTask = nil
    if let subscription {
      await subscription.registry.disconnect(subscription.id)
    }
    subscription = nil
    save()
    subscribers.values.forEach { $0.finish() }
    subscribers.removeAll()
  }

  // MARK: Subscribers

  public func subscribe() -> TodayStatsSubscription {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: TodayStats.self, bufferingPolicy: .bufferingNewest(2))
    subscribers[id] = continuation
    return TodayStatsSubscription(id: id, current: current, stream: stream)
  }

  public func unsubscribe(_ id: UUID) {
    subscribers.removeValue(forKey: id)?.finish()
  }

  public var current: TodayStats {
    var copy = ledger
    copy.roll(to: now(), calendar: calendar)
    return copy.stats(at: now(), titles: titles)
  }

  // MARK: Frames

  func handle(_ frame: ServerFrame) {
    let before = ledger
    let time = now()
    switch frame {
    case let .snapshot(_, sessions):
      states.removeAll()
      for session in sessions where !session.isStoredPiHistory {
        _ = remember(session)
      }
      let keys = Set(states.values.map(\.key))
      ledger.baseline(
        Dictionary(uniqueKeysWithValues: keys.compactMap { key in state(key).map { (key, $0) } }),
        at: time,
        calendar: calendar
      )
    case let .sessionUpdated(_, session) where !session.isStoredPiHistory:
      ledger.roll(to: time, calendar: calendar)
      let old = states[session.id]
      let key = remember(session)
      if let old, old.key != key {
        observe(old.key, at: time)
      }
      if old?.key != key || old?.state != session.state {
        observe(key, at: time)
        if old?.key != key, let raw = session.agentSessionID, let id = UUID(uuidString: raw) {
          requestRecord(id)
        }
      }
    case let .sessionRemoved(_, id):
      guard let old = states.removeValue(forKey: id) else { return }
      observe(old.key, at: time)
    default:
      return
    }
    if ledger != before {
      save()
      publish()
    }
  }

  /// Rolls over at midnight; while an agent works, saves (so a restart loses at most one interval) and
  /// publishes the grown agent time.
  func tick() {
    let day = ledger.dayStart
    ledger.roll(to: now(), calendar: calendar)
    if ledger.dayStart != day {
      titles = titles.filter { ledger.active.contains($0.key) }
    }
    guard ledger.dayStart != day || !ledger.workingSince.isEmpty else { return }
    save()
    publish()
  }

  // MARK: Helpers

  /// Session ids can name repos; the file stores only a hash.
  static func key(_ sessionID: String) -> String {
    PushReference.forSession(sessionID)
  }

  private func remember(_ session: SessionSummary) -> String {
    let native = session.agentSessionID.flatMap(UUID.init(uuidString:))
    let fallback = Self.key(session.id)
    let key = native.map(TodayArchive.key) ?? states[session.id]?.key ?? fallback
    if key != fallback {
      ledger.adopt(fallback, as: key)
    }
    states[session.id] = Presence(key: key, state: session.state)
    titles[key] = session.title.oneLine(limit: 64)
    let repo = session.repoRoot.map { ($0 as NSString).lastPathComponent } ?? session.cwd.flatMap(TodayArchive.repoName)
    ledger.label(key, agent: session.agent, repo: repo)
    return key
  }

  private func state(_ key: String) -> SessionState? {
    let matching = states.values.filter { $0.key == key }.map(\.state)
    return matching.first(where: {
      if case .needsYou = $0 {
        true
      } else {
        false
      }
    })
      ?? matching.first(where: { $0 == .working }) ?? matching.first
  }

  private func observe(_ key: String, at time: Date) {
    ledger.observe(key, state(key) ?? .unknown, at: time, calendar: calendar)
  }

  private func requestRecord(_ id: UUID) {
    guard let archive, pendingRecords[id] == nil else { return }
    let day = ledger.dayStart
    guard pendingRecords.count < 256 else {
      ledger.incompleteWork = true
      return
    }
    pendingRecords[id] = Task {
      let result = await archive.read(id, since: day)
      if !Task.isCancelled {
        incorporate(result, for: day)
      }
      pendingRecords[id] = nil
    }
  }

  private func incorporate(_ result: TodayArchive.Backfill, for day: Date) {
    let before = ledger
    let time = now()
    ledger.roll(to: time, calendar: calendar)
    if result.incomplete, day == ledger.dayStart {
      ledger.incompleteWork = true
    }
    if let record = result.record {
      ledger.merge(record.intervals, for: record.key, at: time)
      if ledger.labels?[record.key] == nil, ledger.active.contains(record.key) {
        ledger.label(record.key, agent: record.agent, repo: record.repo)
      }
    }
    if ledger != before {
      save(); publish()
    }
  }

  private func publish() {
    let stats = ledger.stats(at: now(), titles: titles)
    for continuation in subscribers.values {
      continuation.yield(stats)
    }
  }

  private func save() {
    guard let fileURL else { return }
    ledger.savedAt = now()
    guard let data = try? JSONEncoder().encode(ledger) else { return }
    try? SecureFile.write(data, to: fileURL)
  }
}
