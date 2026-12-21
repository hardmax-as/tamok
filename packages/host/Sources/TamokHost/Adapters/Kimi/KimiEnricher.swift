import Foundation
import TamokProtocol

/// A live Kimi Code TUI found by `TerminalAgentScan`.
struct KimiProcess: Equatable, Sendable {
  var pid: Int32
  /// `pid` first. After an update Kimi runs its new version as a direct child, which then owns the session.
  var pids: [Int32]
  var cwd: String?
  /// The session this process last reported to rosta for resuming (OSC 7577), checked by the keeper.
  var reportedSession: String?

  init(pid: Int32, pids: [Int32]? = nil, cwd: String? = nil, reportedSession: String? = nil) {
    self.pid = pid
    self.pids = pids ?? [pid]
    self.cwd = cwd
    self.reportedSession = reportedSession
  }

  init?(match: AgentProcessMatch, table: ProcessTable, cwd: String?, reported: [Int32: String]) {
    guard match.agent == .kimi, let pid = match.agentPid else { return nil }
    let children = table.children(of: pid).filter { KimiParsers.isInteractive($0.command) }.map(\.pid)
    let pids = [pid] + children
    self.init(pid: pid, pids: pids, cwd: cwd, reportedSession: pids.lazy.compactMap { reported[$0] }.first)
  }
}

/// Finds the session behind each Kimi process and reads its title, state, model and chat from Kimi's own files.
///
/// A process is matched on its pid, never on its folder:
/// 1. the session lock it holds. Kimi takes it when it opens or works in a session and keeps it for three seconds
///    after it stops. The locks are sampled every second while a Kimi runs, so each change of session is seen;
/// 2. the session it reported to rosta (OSC 7577);
/// 3. the session it was last seen in, while it cannot have changed unseen (`keepsSession`).
/// When these name more than one session, or none, the row has no session and no chat.
public actor KimiEnricher {
  private struct Tracked {
    var process: KimiProcess
    let startedAt: Date
    var session: String?
    /// When the process last held the session's lock or reported it.
    var confirmedAt = Date.distantPast
    var lock: KimiStore.Lock?
    var isAmbiguous = false
  }

  /// Shorter than the three seconds a lock outlives its last use, so no session can come and go between two samples.
  static let unseenLimit: Duration = .milliseconds(2800)
  /// `CLOCK_TOLERANCE_MS` in Kimi's `processLiveness.ts`.
  static let clockTolerance: TimeInterval = 5
  static let statusTailBytes = 512 * 1024
  static let transcriptTailBytes = 4 * 1024 * 1024

  /// What the enricher asks the system. Tests replace it.
  struct System: Sendable {
    var store: @Sendable () -> KimiStore? = { KimiStore.configured() }
    var startedAt: @Sendable (Int32) -> Date? = { pid in
      KernelProcess.facts(pid).map {
        Date(timeIntervalSince1970: Double($0.startSeconds) + Double($0.startMicros) / 1e6)
      }
    }

    var lastInput: @Sendable (Int32) -> Date? = KimiTerminal.lastInput
    var clock: @Sendable () -> ContinuousClock.Instant = { .now }
    var date: @Sendable () -> Date = { Date() }
    /// Nil samples only when a row is built.
    var sampleInterval: Duration? = .seconds(1)
  }

  private let system: System
  private var tracked: [Int32: Tracked] = [:]
  private var locks: KimiStore.Locks?
  private var lastSample: ContinuousClock.Instant?
  private var lastEnrich: ContinuousClock.Instant?
  private var sampler: Task<Void, Never>?
  private var tails: [String: Tail] = [:]

  private struct Tail {
    let stat: BoundedFile.Stat
    let isWhole: Bool
    let status: KimiWire.Status
    let preview: String?
    let activity: TailActivity
  }

  init(system: System = System()) {
    self.system = system
  }

  func enrich(processes: [KimiProcess]) -> [Int32: AgentEnrichment] {
    guard !processes.isEmpty else { return [:] }
    lastEnrich = system.clock()
    for process in processes {
      guard let started = system.startedAt(process.pid) else { continue }
      if tracked[process.pid]?.startedAt == started {
        tracked[process.pid]?.process = process
      } else {
        tracked[process.pid] = Tracked(process: process, startedAt: started)
      }
    }
    let store = system.store()
    let isCurrent = store.map(sample) ?? false
    var result: [Int32: AgentEnrichment] = [:]
    for process in processes {
      if let reported = process.reportedSession {
        apply(reported: reported, to: process.pid)
      }
      let entry = isCurrent ? tracked[process.pid] : nil
      result[process.pid] = store.flatMap { store in
        entry?.session.flatMap { enrichment(process, session: $0, lock: entry?.lock, store: store) }
      } ?? unmatched(process)
    }
    let live = Set(tracked.values.compactMap(\.session))
    tails = tails.filter { live.contains($0.key) }
    startSampler()
    return result
  }

  /// A report is Kimi's own word for what is on screen, unless a lock says otherwise at the same moment.
  private func apply(reported: String, to pid: Int32) {
    guard var entry = tracked[pid] else { return }
    let agrees = !entry.isAmbiguous && (entry.lock == nil || entry.lock?.session == reported)
    entry.session = agrees ? reported : nil
    entry.confirmedAt = system.date()
    tracked[pid] = entry
  }

  // MARK: Locks

  /// Rows are built every two seconds plus the time all sources take, which is too seldom to see every lock.
  private func startSampler() {
    guard sampler == nil, let interval = system.sampleInterval, !tracked.isEmpty else { return }
    sampler = Task { [weak self] in
      repeat {
        try? await Task.sleep(for: interval)
      } while await self?.tick() == true
    }
  }

  /// False ends the sampler: no Kimi runs, or nobody asks for rows any more.
  private func tick() -> Bool {
    let isWanted = lastEnrich.map { system.clock() - $0 < .seconds(30) } ?? false
    guard isWanted, let store = system.store() else {
      sampler = nil
      return false
    }
    _ = sample(store)
    if tracked.isEmpty {
      sampler = nil
      return false
    }
    return true
  }

  /// Brings every known process up to date with the locks. False when a lock could not be read: it could be any
  /// process's, so nothing is known until the next sample.
  private func sample(_ store: KimiStore) -> Bool {
    let sampledAt = system.clock()
    let previous = locks
    let current = store.locks(unchangedFrom: previous)
    guard current.isComplete else { return false }
    // Every session a process opens takes a lock, so either the samples were close enough to see each one, or the
    // folder is untouched since the last.
    let sawEverything = lastSample.map { system.clock() - $0 < Self.unseenLimit } ?? false
      || (previous != nil && previous?.stamp == current.stamp)
    tracked = tracked.filter { system.startedAt($0.key) == $0.value.startedAt }
    for (pid, var entry) in tracked {
      let held = current.held.filter { owns($0, process: entry.process, store: store) }
      entry.isAmbiguous = held.count > 1
      entry.lock = held.count == 1 ? held[0] : nil
      if let lock = entry.lock {
        entry.session = lock.session
        entry.confirmedAt = system.date()
      } else if entry.isAmbiguous || !sawEverything || !keepsSession(entry, locks: current.held, store: store) {
        entry.session = nil
      }
      tracked[pid] = entry
    }
    locks = current
    lastSample = sampledAt
    return true
  }

  /// Whether a process without a lock is still in the session it was last seen in. Another live process with a lock
  /// can have taken that session over. It can also be working in a session this one opened: Kimi opens an occupied
  /// session read-only, without a lock. That takes a session of the same workspace and a key press in this terminal
  /// while the other process has it. Such a key press is usually just typing, but no chat is better than a wrong one.
  private func keepsSession(_ entry: Tracked, locks: [KimiStore.Lock], store: KimiStore) -> Bool {
    guard let session = entry.session else { return false }
    let others = locks.filter { isLive($0) }
    if others.contains(where: { $0.session == session }) {
      return false
    }
    func workspace(_ session: String) -> String? {
      store.sessionDirectory(session).map { ($0 as NSString).deletingLastPathComponent }
    }
    guard !others.isEmpty, let own = workspace(session) else { return true }
    let occupied = others.filter { workspace($0.session) == own }.map(\.startedAt)
    guard let since = occupied.min() else { return true }
    guard let input = system.lastInput(entry.process.pid) else { return false }
    return input + KimiTerminal.inputTimeLag <= max(entry.confirmedAt, since)
  }

  /// False for a lock left by a killed process, also when its pid now belongs to another.
  private func isLive(_ lock: KimiStore.Lock) -> Bool {
    system.startedAt(lock.pid).map { lock.startedAt >= $0 - Self.clockTolerance } ?? false
  }

  /// The pid must be this process and not an earlier one with the same number. A home folder shared between
  /// machines can hold another machine's lock with an equal pid, so the host name or the folder must agree too.
  private func owns(_ lock: KimiStore.Lock, process: KimiProcess, store: KimiStore) -> Bool {
    guard process.pids.contains(lock.pid), isLive(lock) else { return false }
    if lock.hostname == KimiStore.hostname {
      return true
    }
    guard let cwd = process.cwd, let directory = store.sessionDirectory(lock.session) else { return false }
    return store.state(in: directory)?.cwd == cwd
  }

  private func unmatched(_ process: KimiProcess) -> AgentEnrichment {
    AgentEnrichment(
      agent: .kimi, title: Self.title(cwd: process.cwd), state: .unknown, statusSource: .heuristic,
      // A fixed time: a row stamped with the time of each scan would look active and be sent every time.
      updatedAt: system.startedAt(process.pid), cwd: process.cwd
    )
  }

  /// A session has no title before its first message.
  private static func title(cwd: String?) -> String? {
    cwd.map { "Kimi · " + ($0 as NSString).lastPathComponent.oneLine(limit: 140) }
  }

  private func enrichment(
    _ process: KimiProcess, session: String, lock: KimiStore.Lock?, store: KimiStore
  ) -> AgentEnrichment? {
    guard let directory = store.sessionDirectory(session), let state = store.state(in: directory) else { return nil }
    let path = KimiStore.wirePath(in: directory)
    let tail = tail(session, path: path)
    return AgentEnrichment(
      agent: .kimi,
      agentSessionID: session,
      title: state.title?.oneLine(limit: WireLimits.maxPreviewCharacters) ?? Self.title(cwd: process.cwd ?? state.cwd),
      state: tail.map { $0.status.state(lockedSince: lock?.startedAt, isWhole: $0.isWhole) } ?? .unknown,
      statusSource: tail == nil ? .heuristic : .stateFile,
      updatedAt: tail?.status.lastEventAt ?? tail?.activity.lastActivityAt ?? system.startedAt(process.pid),
      cwd: process.cwd ?? state.cwd,
      preview: tail?.preview,
      transcriptPath: tail == nil ? nil : path,
      lastActivityAt: tail?.activity.lastActivityAt,
      activityLine: tail?.activity.activityLine,
      model: tail?.status.model
    )
  }

  /// Nil when the record is missing or written in a version this host cannot read.
  private func tail(_ session: String, path: String) -> Tail? {
    let cached = tails[session]
    let tail = BoundedFile.open(path, io: KimiFileIO()) { file -> Tail? in
      if let cached, cached.stat == file.stat {
        return cached
      }
      guard var slice = Self.slice(file, maxBytes: Self.statusTailBytes) else { return nil }
      var status = KimiWire.status(slice.data)
      if status.lastEventAt == nil, slice.offset > 0, let more = Self.slice(file, maxBytes: Self.transcriptTailBytes) {
        // One record, such as an image a tool returned, can be larger than the whole slice.
        slice = more
        status = KimiWire.status(more.data)
      }
      let entries = KimiWire.transcript(slice.data, startingAt: slice.offset, limit: 50)
      return Tail(
        stat: file.stat,
        isWhole: slice.offset == 0,
        status: status,
        preview: entries.last { $0.role == .assistant }?.text.oneLine(limit: WireLimits.maxPreviewCharacters),
        activity: TailActivity(
          lastActivityAt: entries.last?.timestamp, activityLine: entries.last.flatMap(ActivityLine.from)
        )
      )
    }
    tails[session] = tail
    return tail
  }

  private static func slice(_ file: BoundedFile.Opened, maxBytes: Int) -> (data: Data, offset: UInt64)? {
    guard let header = file.firstLine(maxBytes: 4096), KimiWire.isReadable(header: header),
          let data = file.tail(maxBytes: maxBytes) else { return nil }
    return (data, file.stat.size - UInt64(data.count))
  }

  func transcript(path: String, limit: Int) -> [TranscriptEntry] {
    BoundedFile.open(path, io: KimiFileIO()) { file in
      Self.slice(file, maxBytes: Self.transcriptTailBytes).map {
        KimiWire.transcript($0.data, startingAt: $0.offset, limit: limit)
      }
    } ?? []
  }
}
