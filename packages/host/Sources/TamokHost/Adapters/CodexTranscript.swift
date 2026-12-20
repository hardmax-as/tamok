import Foundation
import TamokProtocol

extension CodexParsers {
  /// `response_item` messages (user/assistant `input_text`/`output_text`) and tool calls
  /// (`function_call`, `custom_tool_call`, `local_shell_call`). Developer messages, reasoning and
  /// unmatched tool outputs are skipped, as is text that starts with `<`. Returns the last `limit`.
  public static func transcript(_ data: Data, limit: Int, startingAt start: UInt64 = 0) -> [TranscriptEntry] {
    var entries: [TranscriptEntry] = []
    var calls: [String: Int] = [:]
    var turn = TranscriptTurn()
    for record in TranscriptRecord.records(data, startingAt: start) {
      let line = record.object
      guard let payload = line["payload"] as? [String: Any] else { continue }
      if line["type"] as? String == "event_msg" {
        turn.handle(payload, timestamp: line["timestamp"], entries: &entries)
        continue
      }
      guard line["type"] as? String == "response_item" else { continue }
      let timestamp = ISODate.parse(line["timestamp"])
      appendResponse(payload, fallbackID: record.fallbackID, timestamp: timestamp, entries: &entries, calls: &calls)
    }
    return Array(entries.suffix(max(0, limit)))
  }

  private static func appendResponse(
    _ payload: [String: Any], fallbackID: @autoclosure () -> String, timestamp: Date?, entries: inout [TranscriptEntry],
    calls: inout [String: Int]
  ) {
    let id = payload["id"] as? String ?? payload["call_id"] as? String ?? fallbackID()
    switch payload["type"] as? String {
    case "message":
      guard let roleName = payload["role"] as? String, roleName == "user" || roleName == "assistant",
            let text = ClaudeParsers.visibleText(messageText(payload["content"]))
      else { return }
      let role: TranscriptEntry.Role = roleName == "user" ? .user : .assistant
      entries.append(TranscriptEntry(id: id, role: role, text: text, timestamp: timestamp))
    case "function_call", "custom_tool_call", "local_shell_call":
      let name = (payload["name"] as? String ?? "shell").oneLine(limit: 100)
      let summary = toolSummary(payload)
      if let call = payload["call_id"] as? String {
        calls[call] = entries.count
      }
      var entry = TranscriptEntry(id: id, role: .tool, text: summary, toolName: name, timestamp: timestamp)
      entry.toolFilePaths = patchTargets(payload)
      entries.append(entry)
    case "function_call_output", "custom_tool_call_output", "local_shell_call_output":
      guard let call = payload["call_id"] as? String, let index = calls.removeValue(forKey: call) else { return }
      entries[index].toolResult = toolResult(payload, timestamp: timestamp)
    default:
      break
    }
  }

  static let textBlockTypes: Set<String> = ["text", "input_text", "output_text"]

  static func messageText(_ content: Any?) -> String? {
    if let text = content as? String {
      return text
    }
    guard let blocks = content as? [[String: Any]] else { return nil }
    let texts = blocks.compactMap { block -> String? in
      guard let type = block["type"] as? String, textBlockTypes.contains(type) else { return nil }
      return block["text"] as? String
    }
    return texts.isEmpty ? nil : texts.joined(separator: "\n")
  }

  /// One line for a tool call: `input` (custom tools such as apply_patch) or the `cmd`/`command` in
  /// `arguments`, capped.
  static func toolSummary(_ payload: [String: Any]) -> String {
    if let action = payload["action"] as? [String: Any], let command = action["command"] as? [String] {
      return command.joined(separator: " ").oneLine(limit: 500)
    }
    if let input = payload["input"] as? String {
      return input.oneLine(limit: 500)
    }
    if let arguments = payload["arguments"] as? String,
       let object = JSONLines.object(Data(arguments.utf8))
    {
      for key in ["cmd", "command", "path", "query"] {
        if let value = object[key] as? String {
          return value.oneLine(limit: 500)
        }
        if let value = object[key] as? [String] {
          return value.joined(separator: " ").oneLine(limit: 500)
        }
      }
    }
    return ""
  }
}
