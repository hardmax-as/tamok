import Foundation
import TamokProtocol

extension TranscriptEntry {
  mutating func recordTurnEnd(timestamp rawTime: Any?, milliseconds: Any?) {
    if let end = ISODate.parse(rawTime), timestamp.map({ end >= $0 }) ?? true {
      timestamp = end
    }
    if let duration = milliseconds as? Int, duration >= 0 {
      turnDurationMs = duration
    }
  }
}

extension CodexParsers {
  struct TranscriptTurn {
    private var firstEntry = 0
    private var id: String?

    mutating func handle(_ payload: [String: Any], timestamp: Any?, entries: inout [TranscriptEntry]) {
      let eventID = payload["turn_id"] as? String
      switch payload["type"] as? String {
      case "task_started", "turn_started":
        firstEntry = entries.count
        id = eventID
      case "task_complete", "turn_complete", "turn_aborted":
        if let id, let eventID, id != eventID {
          return
        }
        if payload["type"] as? String != "turn_aborted", entries.count > firstEntry, entries.last?.role == .assistant {
          entries[entries.count - 1].recordTurnEnd(timestamp: timestamp, milliseconds: payload["duration_ms"])
        }
        firstEntry = entries.count
        id = nil
      default: break
      }
    }
  }
}
