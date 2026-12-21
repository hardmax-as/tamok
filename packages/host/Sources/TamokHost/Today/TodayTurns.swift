import Foundation

/// Only turn boundaries and timestamps survive parsing. A truncated turn never runs on to the current time.
enum TodayTurns {
  static func parse(
    _ data: Data,
    agent: AgentKind,
    sessionID: UUID? = nil
  ) -> (intervals: [TodayLedger.Interval], incomplete: Bool) {
    var turn = Turn()
    let deadline = ContinuousClock.now + .seconds(2)
    let newline = Data([10])
    var cursor = data.startIndex
    var remaining = 50000
    var incomplete = false
    while cursor < data.endIndex {
      guard remaining > 0, ContinuousClock.now < deadline, !Task.isCancelled else {
        incomplete = true
        break
      }
      let boundary = data.range(of: newline, in: cursor ..< data.endIndex)
      let line = data[cursor ..< (boundary?.lowerBound ?? data.endIndex)]
      cursor = boundary?.upperBound ?? data.endIndex
      remaining -= 1
      guard line.count <= 2 * 1024 * 1024 else {
        turn.finish()
        incomplete = true
        continue
      }
      guard let row = JSONLines.object(Data(line)),
            let date = ISODate.parse(row["timestamp"]) else { continue }
      switch agent {
      case .claude:
        if let sessionID, let raw = row["sessionId"] as? String, UUID(uuidString: raw) != sessionID {
          continue
        }
        turn.claude(row, at: date)
      case .codex: turn.codex(row, at: date)
      case .opencode, .gemini, .pi, .kimi: return ([], false)
      }
    }
    turn.finish()
    return (turn.result, incomplete)
  }

  private struct Turn {
    var start: Date?
    var end: Date?
    var explicitStart = false
    var result: [TodayLedger.Interval] = []

    mutating func finish() {
      if let start, let end, end > start {
        result.append(.init(start: start, end: end))
      }
      start = nil
      end = nil
      explicitStart = false
    }

    mutating func claude(_ row: [String: Any], at date: Date) {
      guard row["isMeta"] as? Bool != true, row["isSidechain"] as? Bool != true,
            let message = row["message"] as? [String: Any] else { return }
      switch row["type"] as? String {
      case "user":
        let blocks = message["content"] as? [[String: Any]]
        if blocks?.contains(where: { $0["type"] as? String == "tool_result" }) != true {
          finish()
          start = date
        }
      case "assistant":
        end = date
        if message["stop_reason"] as? String == "end_turn" {
          finish()
        }
      default: break
      }
    }

    mutating func codex(_ row: [String: Any], at date: Date) {
      if row["type"] as? String == "response_item", start != nil {
        end = date
      }
      guard row["type"] as? String == "event_msg", let payload = row["payload"] as? [String: Any] else { return }
      switch payload["type"] as? String {
      case "task_started":
        finish()
        start = date
        explicitStart = true
      case "user_message":
        start = start ?? date
      case "task_complete", "turn_aborted":
        if start == nil, let ms = payload["duration_ms"] as? Double, (0 ... 604_800_000).contains(ms) {
          start = date.addingTimeInterval(-ms / 1000)
        }
        end = date
        finish()
      case "agent_message":
        end = date
        if !explicitStart, payload["phase"] as? String != "commentary" {
          finish()
        }
      default: break
      }
    }
  }
}
