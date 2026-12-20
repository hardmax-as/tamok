import Foundation

extension ClaudeParsers {
  struct TurnEnd {
    var at: Date
    var backgroundShell = false

    func explainsShell(reportedAt: Date?) -> Bool {
      backgroundShell || reportedAt.map { at >= $0 } == true
    }
  }

  private enum TurnEvent {
    case ended(Date)
    case prompt
    case message
    case backgroundTask(String)
    case taskFinished(String)
  }

  /// A stop hook may continue the turn. Its duration record closes it. Check that turn
  /// for a Bash result which handed back a job with no subsequent completion notice.
  static func latestTurnEnd(_ data: Data) -> TurnEnd? {
    var end: TurnEnd?
    var finishedTasks = Set<String>()
    for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
      guard line.count <= 2 * 1024 * 1024, let object = JSONLines.object(Data(line)),
            object["isSidechain"] as? Bool != true, let event = turnEvent(object) else { continue }
      switch event {
      case let .taskFinished(id): finishedTasks.insert(id)
      case let .ended(date):
        if end != nil {
          return end
        }
        end = TurnEnd(at: date)
      case .prompt: return end
      case .message:
        if end == nil {
          return nil
        }
      case let .backgroundTask(id):
        if end == nil || !finishedTasks.contains(id) {
          return end.map { TurnEnd(at: $0.at, backgroundShell: true) }
        }
      }
    }
    return end
  }

  private static func turnEvent(_ object: [String: Any]) -> TurnEvent? {
    if let text = notificationText(object), text.hasPrefix("<task-notification>") {
      guard text.firstMatch(of: /<status>(?:completed|failed|killed|stopped)<\/status>/) != nil,
            let id = text.firstMatch(of: /<task-id>([^<]{1,64})<\/task-id>/)?.1 else { return nil }
      return .taskFinished(String(id))
    }
    guard object["isMeta"] as? Bool != true else { return nil }
    switch object["type"] as? String {
    case "system" where object["subtype"] as? String == "turn_duration":
      return ISODate.parse(object["timestamp"]).map(TurnEvent.ended)
    case "assistant": return .message
    case "user":
      if let result = object["toolUseResult"] as? [String: Any],
         let id = result["backgroundTaskId"] as? String, !id.isEmpty
      {
        return .backgroundTask(id)
      }
      let content = (object["message"] as? [String: Any])?["content"]
      let hasText = (content as? [[String: Any]])?.contains { $0["type"] as? String == "text" } == true
      return content is String || hasText ? .prompt : .message
    default: return nil
    }
  }
}
