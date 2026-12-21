import Foundation
import TamokProtocol

/// A live Kimi Code TUI found by `TerminalAgentScan`.
struct KimiProcess: Equatable, Sendable {
  var pid: Int32
  /// `pid` first. After an update Kimi runs its new version as a direct child, which then has the session open.
  var pids: [Int32]
  var cwd: String?

  init(pid: Int32, pids: [Int32]? = nil, cwd: String? = nil) {
    self.pid = pid
    self.pids = pids ?? [pid]
    self.cwd = cwd
  }

  init?(match: AgentProcessMatch, table: ProcessTable, cwd: String?) {
    guard match.agent == .kimi, let pid = match.agentPid else { return nil }
    let children = table.children(of: pid).filter { KimiParsers.isInteractive($0.command) }.map(\.pid)
    self.init(pid: pid, pids: [pid] + children, cwd: cwd)
  }
}

/// Finds the session behind each Kimi process and reads its title, state, model and chat from Kimi's own files.
///
/// A process is matched by the marker it keeps in the session it has open, which carries its pid and start time. The
/// folder is never used. Without a marker, or with markers in more than one session, the row has no session and no
/// chat.
public actor KimiEnricher {
  static let statusTailBytes = 512 * 1024
  static let transcriptTailBytes = 4 * 1024 * 1024

  private let store: @Sendable () -> KimiStore?
  private let startedAt: @Sendable (Int32) -> Date?
  /// The marker last found for each process. While it is there, the process still has that session open.
  private var markers: [Int32: String] = [:]
  private var tails: [String: Tail] = [:]

  private struct Tail {
    let stat: BoundedFile.Stat
    let isWhole: Bool
    let status: KimiWire.Status
    let preview: String?
    let activity: TailActivity
  }

  init(
    store: @escaping @Sendable () -> KimiStore? = { KimiStore.configured() },
    startedAt: @escaping @Sendable (Int32) -> Date? = KimiEnricher.processStart
  ) {
    self.store = store
    self.startedAt = startedAt
  }

  static func processStart(_ pid: Int32) -> Date? {
    KernelProcess.facts(pid).map { Date(timeIntervalSince1970: Double($0.startSeconds) + Double($0.startMicros) / 1e6) }
  }

  func enrich(processes: [KimiProcess]) -> [Int32: AgentEnrichment] {
    guard !processes.isEmpty else { return [:] }
    let store = store()
    let open = store.map { openSessions(processes, store: $0) } ?? [:]
    let result = processes.map { process in
      let found = open[process.pid].flatMap { open in store.flatMap { enrichment(process, open: open, store: $0) } }
      return (process.pid, found ?? unmatched(process))
    }
    let live = Set(markers.values.map { KimiStore.Open(marker: $0, openedAt: .distantPast).session })
    tails = tails.filter { live.contains($0.key) }
    return Dictionary(result) { first, _ in first }
  }

  private func openSessions(_ processes: [KimiProcess], store: KimiStore) -> [Int32: KimiStore.Open] {
    var result: [Int32: KimiStore.Open] = [:]
    var unknown: [Int32: [Int32: Date]] = [:]
    for process in processes {
      let starts = Dictionary(process.pids.compactMap { pid in startedAt(pid).map { (pid, $0) } }) { first, _ in first }
      if let open = markers[process.pid].flatMap({ store.marker($0, processes: starts) }) {
        result[process.pid] = open
      } else {
        unknown[process.pid] = starts
      }
    }
    if !unknown.isEmpty {
      let all = unknown.values.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
      let found = store.openSessions(of: all) ?? []
      for (pid, starts) in unknown {
        let own = found.filter { store.marker($0.marker, processes: starts) != nil }
        result[pid] = Set(own.map(\.session)).count == 1 ? own.first : nil
        markers[pid] = result[pid]?.marker
      }
    }
    markers = markers.filter { result[$0.key] != nil || startedAt($0.key) != nil }
    return result
  }

  private func unmatched(_ process: KimiProcess) -> AgentEnrichment {
    AgentEnrichment(
      agent: .kimi, title: Self.title(cwd: process.cwd), state: .unknown, statusSource: .heuristic,
      // A fixed time: a row stamped with the time of each scan would look active and be sent every time.
      updatedAt: startedAt(process.pid), cwd: process.cwd
    )
  }

  /// Kimi makes a session with the first message, and names it after that.
  private static func title(cwd: String?) -> String? {
    cwd.map { "Kimi · " + ($0 as NSString).lastPathComponent.oneLine(limit: 140) }
  }

  private func enrichment(_ process: KimiProcess, open: KimiStore.Open, store: KimiStore) -> AgentEnrichment? {
    guard let state = store.state(in: open.directory) else { return nil }
    let path = KimiStore.wirePath(in: open.directory)
    let tail = tail(open.session, path: path)
    return AgentEnrichment(
      agent: .kimi,
      agentSessionID: open.session,
      title: state.title?.oneLine(limit: WireLimits.maxPreviewCharacters) ?? Self.title(cwd: process.cwd ?? state.cwd),
      state: tail.map { $0.status.state(openedAt: open.openedAt, isWhole: $0.isWhole) } ?? .unknown,
      statusSource: tail == nil ? .heuristic : .stateFile,
      updatedAt: tail?.status.lastEventAt ?? tail?.activity.lastActivityAt ?? startedAt(process.pid),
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
