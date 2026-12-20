import Foundation
import TamokProtocol

/// What a terminal's program status records say about the session in it.
public struct ProgramStatusSummary: Equatable, Sendable {
  public var state: SessionState
  /// The most urgent record's `msg` (or `title`), disarmed and cut to one row line; nil when it has none.
  public var activity: String?
  /// The record's `app`, inherited from the nearest ancestor that has one.
  public var app: String?
  /// When `state` last changed: a report that only repeats the state does not move it.
  public var changedAt: Date
  var broadcastStatus: BroadcastStatus?
}

/// The OSC 7501 records of one terminal (rev 0.4 lifetime rules): one record per id, each report replaces its
/// record whole, `clear` removes a subtree, a new prompt ends `working` and `blocked`, `RIS` removes all, and
/// at `maxRecords` the least recently updated record goes.
public struct ProgramStatusRecords: Sendable {
  public static let maxRecords = 256

  struct Record: Sendable {
    var report: ProgramStatusReport
    var updatedAt: Date
    var order: UInt64
  }

  private var records: [String: Record] = [:]
  private var broadcastStatus: BroadcastStatus?
  private var counter: UInt64 = 0
  private var lastState: SessionState?
  private var changedAt = Date.distantPast

  public init() {}

  public var count: Int {
    records.count
  }

  public mutating func apply(_ event: ProgramStatusEvent, at time: Date) {
    broadcastStatus = nil
    switch event {
    case let .report(report):
      apply(report, at: time)
      if report.id.isEmpty, report.state == .idle, mostUrgent?.report.id == "" {
        broadcastStatus = BroadcastStatus(at: time, app: report.app)
      }
    case .promptStart:
      records = records.filter { $0.value.report.state != .working && $0.value.report.state != .blocked }
    case .reset:
      records.removeAll()
    }
    noteChange(at: time)
  }

  /// The program in the terminal exited: `working` and `blocked` end, `done` and `error` stay.
  public mutating func processExited(at time: Date) {
    apply(.promptStart, at: time)
  }

  private mutating func apply(_ report: ProgramStatusReport, at time: Date) {
    if report.state == .clear {
      guard !report.id.isEmpty else {
        records.removeAll()
        return
      }
      records = records.filter { $0.key != report.id && !$0.key.hasPrefix(report.id + "/") }
      return
    }
    counter += 1
    records[report.id] = Record(report: report, updatedAt: time, order: counter)
    if records.count > Self.maxRecords, let oldest = records.min(by: { $0.value.order < $1.value.order }) {
      records.removeValue(forKey: oldest.key)
    }
  }

  private mutating func noteChange(at time: Date) {
    let state = mostUrgent.map { Self.sessionState($0.report) }
    if state != lastState {
      lastState = state
      changedAt = time
    }
  }

  /// Nil when no record is left.
  public var summary: ProgramStatusSummary? {
    guard let record = mostUrgent else { return nil }
    let text = record.report.displayMessage ?? record.report.displayTitle
    return ProgramStatusSummary(
      state: Self.sessionState(record.report),
      activity: text.map(ActivityLine.cap),
      app: app(for: record.report.id),
      changedAt: changedAt,
      broadcastStatus: broadcastStatus
    )
  }

  /// Blocked first (someone must act), then working, error, done and idle; the newest record among equals.
  private var mostUrgent: Record? {
    records.values.max { lhs, rhs in
      let left = lhs.report.state.urgency
      let right = rhs.report.state.urgency
      return left != right ? left < right : lhs.order < rhs.order
    }
  }

  static func sessionState(_ report: ProgramStatusReport) -> SessionState {
    report.state.sessionState(kind: report.kind)
  }

  private func app(for id: String) -> String? {
    var path = id
    while true {
      if let app = records[path]?.report.app {
        return app
      }
      guard !path.isEmpty else { return nil }
      path = path.split(separator: "/").dropLast().joined(separator: "/")
    }
  }
}
