import Foundation
import TamokProtocol

public extension CodexParsers {
  struct TurnStatus: Equatable, Sendable {
    /// True for an open turn, false after its end, nil when the slice carries no turn evidence.
    public var inTurn: Bool?
    /// Timestamp of the record that established this state.
    public var lastEventAt: Date?
    /// The newest turn-end event type (`task_complete`, `turn_aborted`, `agent_message`), nil when none.
    public var lastEnd: String?
    var stoppedOnError = false

    var state: SessionState {
      switch inTurn {
      case true?: .working
      case false?: stoppedOnError ? .failed : .idle
      case nil: .unknown
      }
    }
  }

  private static let turnStarts: Set<String> = ["task_started", "turn_started", "user_message"]
  private static let turnEnds: Set<String> = ["task_complete", "turn_complete", "turn_aborted", "agent_message"]

  /// Turn state from `event_msg` lines (`task_started`/`task_complete`/`turn_aborted`, with the older
  /// `user_message`/`agent_message` as fallback).
  static func turnStatus(_ data: Data) -> TurnStatus {
    var status = TurnStatus()
    var modernTurn = false
    var openTurnID: String?
    for line in JSONLines.objects(data) {
      guard let payload = line["payload"] as? [String: Any] else { continue }
      let type = payload["type"] as? String ?? ""
      switch line["type"] as? String {
      case "event_msg" where turnStarts.contains(type):
        status.inTurn = true
        status.stoppedOnError = false
        if type != "user_message" {
          openTurnID = payload["turn_id"] as? String
          modernTurn = true
        }
      case "event_msg" where turnEnds.contains(type):
        // A mid-turn assistant message can be commentary. Modern turns end explicitly.
        if type == "agent_message", modernTurn || payload["phase"] as? String == "commentary" {
          continue
        }
        let turnID = payload["turn_id"] as? String
        if let openTurnID, let turnID, openTurnID != turnID {
          continue
        }
        openTurnID = nil
        status.inTurn = false
        let error = payload["error"] as? [String: Any]
        status.stoppedOnError = type != "agent_message" && turnID?.isEmpty == false
          && error?["message"] is String && ISODate.parse(line["timestamp"]) != nil
        status.lastEnd = type
        modernTurn = false
      default:
        // A bounded tail can start mid-turn. Tool calls and usage tagged with a turn are positive
        // evidence while a boundary is out of view. Housekeeping after an explicit end cannot reopen it.
        guard status.inTurn == nil, Self.isTurnActivity(line["type"] as? String, payload: payload) else { continue }
        status.inTurn = true
      }
      status.lastEventAt = ISODate.parse(line["timestamp"])
    }
    return status
  }

  private static func isTurnActivity(_ record: String?, payload: [String: Any]) -> Bool {
    switch record {
    case "token_usage_record": payload["turn_id"] is String
    case "event_msg": payload["type"] as? String == "item_completed" && payload["turn_id"] is String
    case "response_item":
      [
        "function_call",
        "custom_tool_call",
        "local_shell_call",
        "function_call_output",
        "custom_tool_call_output",
        "reasoning",
      ].contains(payload["type"] as? String ?? "")
    default: false
    }
  }
}
