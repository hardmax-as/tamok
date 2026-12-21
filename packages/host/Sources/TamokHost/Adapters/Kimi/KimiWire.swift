import Foundation
import TamokProtocol

/// Kimi Code's session record `agents/main/wire.jsonl` (wire protocol 1.5): one JSON object per line with a `type`
/// and a millisecond `time`. Only the record types used here are read; unknown ones are skipped.
enum KimiWire {
  /// The newest reader version this parser implements. Kimi raises `min_protocol_version` when an older reader
  /// would misread a file.
  static let readerVersion = [1, 5]

  /// The first line: `{"type":"metadata","protocol_version":"1.5","min_protocol_version":"1.5",…}`.
  static func isReadable(header: Data) -> Bool {
    guard let object = JSONLines.object(header), object["type"] as? String == "metadata",
          let version = version(object["protocol_version"]), version.first == readerVersion.first
    else { return false }
    guard let minimum = object["min_protocol_version"] else { return true }
    guard let minimum = Self.version(minimum) else { return false }
    return !readerVersion.lexicographicallyPrecedes(minimum)
  }

  private static func version(_ value: Any?) -> [Int]? {
    guard let text = value as? String, text.utf8.count <= 16 else { return nil }
    let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    return parts.isEmpty || parts.contains(nil) ? nil : parts.compactMap(\.self)
  }

  // MARK: Status

  struct Request: Equatable, Sendable {
    let reason: SessionState.NeedsYouReason
    let at: Date
  }

  /// What the end of the record says about the current turn.
  struct Status: Equatable, Sendable {
    /// When the open turn was first seen in the slice; nil when there is none.
    var turnSince: Date?
    var compactingSince: Date?
    /// Open `interaction.request` ids: what the user must answer.
    var requests: [String: Request] = [:]
    var failed = false
    /// Nil when the slice says nothing about turns.
    var lastEventAt: Date?
    var model: SessionModel?

    /// `openedAt`: when the process opened the session. Kimi ends every turn in the record, so an open turn or
    /// request from before that was left by a run that was killed, or belongs to another Kimi with the same session.
    /// `isWhole` is false when older records were not read.
    func state(openedAt: Date, isWhole: Bool) -> SessionState {
      func isCurrent(_ date: Date?) -> Bool {
        date.map { $0 >= openedAt - 1 } ?? false
      }
      let reasons = requests.values.filter { isCurrent($0.at) }.map(\.reason)
      if !reasons.isEmpty {
        return .needsYou(reason: reasons.contains(.permission) ? .permission : .question)
      }
      if isCurrent(turnSince) || isCurrent(compactingSince) {
        return .working
      }
      if lastEventAt == nil, !isWhole {
        return .unknown
      }
      return failed ? .failed : .idle
    }
  }

  static func status(_ data: Data) -> Status {
    var status = Status()
    for record in JSONLines.objects(data) {
      apply(record, to: &status)
    }
    return status
  }

  private static func apply(_ record: [String: Any], to status: inout Status) {
    guard let time = ISODate.fromMilliseconds(record["time"]) else { return }
    switch record["type"] as? String {
    case "turn.prompt":
      status.turnSince = time
      status.failed = false
      status.requests.removeAll()
    case "context.append_loop_event":
      // Only a new step can reopen a turn that ended; a tail can also start in the middle of one.
      let event = record["event"] as? [String: Any]
      let type = event?["type"] as? String
      if status.lastEventAt == nil || type == "step.begin" {
        status.turnSince = status.turnSince ?? time
      }
      setModel(event?["model"], effort: nil, to: &status)
    case "turn.ended":
      status.turnSince = nil
      status.failed = ["failed", "blocked"].contains(record["reason"] as? String)
      status.requests.removeAll()
    case "interaction.request", "interaction.resolved":
      guard let id = record["id"] as? String else { return }
      let reasons: [String: SessionState.NeedsYouReason] = ["approval": .permission, "question": .question]
      // A resolution has no kind, which clears the request.
      status.requests[id] = (record["kind"] as? String).flatMap { reasons[$0] }.map { .init(reason: $0, at: time) }
    case "full_compaction.begin", "full_compaction.complete", "full_compaction.cancel":
      status.compactingSince = record["type"] as? String == "full_compaction.begin" ? time : nil
    case "config.update", "profile.bind":
      setModel(record["modelAlias"], effort: record["thinkingEffort"] ?? record["thinkingLevel"], to: &status)
      return
    default:
      return
    }
    status.lastEventAt = time
  }

  /// An alias is `<provider>/<model>` (`kimi-code/k3`); the row shows the model. The end of each step names only the
  /// model, which keeps it known when the alias is too far back.
  private static func setModel(_ alias: Any?, effort: Any?, to status: inout Status) {
    var model = status.model ?? SessionModel()
    if let alias = alias as? String, let name = alias.split(separator: "/").last {
      model.name = String(name).oneLine(limit: 100)
    }
    if let effort = effort as? String {
      model.effort = effort == "off" ? nil : effort.oneLine(limit: 40)
    }
    status.model = model.name == nil ? nil : model
  }
}
