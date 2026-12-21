import Foundation
import TamokProtocol

extension KimiWire {
  /// The last `limit` chat entries in a slice of the record. `offset` is where the slice starts in the file, so an
  /// entry keeps its id while the file grows.
  static func transcript(_ data: Data, startingAt offset: UInt64 = 0, limit: Int) -> [TranscriptEntry] {
    guard limit > 0 else { return [] }
    var chat = Chat()
    for record in TranscriptRecord.records(data, startingAt: offset) {
      chat.apply(record)
    }
    return Array(chat.entries.suffix(limit))
  }

  private struct Chat {
    var entries: [TranscriptEntry] = []
    /// Index in `entries` of each tool call that has no result yet.
    private var openTools: [String: Int] = [:]
    /// Where each turn the user can undo starts.
    private var turns: [Int] = []
    /// An undo never reaches past a compaction.
    private var undoFloor = 0
    private var turnStart = 0

    mutating func apply(_ record: TranscriptRecord) {
      let object = record.object
      let time = ISODate.fromMilliseconds(object["time"])
      switch object["type"] as? String {
      case "turn.prompt":
        beginTurn(object)
      case "context.append_message":
        guard let message = object["message"] as? [String: Any] else { return }
        append(message, id: record.fallbackID, time: time)
      case "context.append_loop_event":
        guard let event = object["event"] as? [String: Any] else { return }
        append(event: event, id: record.fallbackID, time: time)
      case "context.undo":
        undo((object["count"] as? NSNumber)?.intValue ?? 0)
      case "context.clear":
        cut(to: 0)
        undoFloor = 0
      case "context.apply_compaction":
        compact(KimiWire.compactionText(object), id: record.fallbackID, time: time)
      case "turn.ended":
        endTurn(object, time: time)
      default:
        return
      }
    }

    private mutating func beginTurn(_ prompt: [String: Any]) {
      turnStart = entries.count
      if KimiWire.canUndo(prompt) {
        turns.append(entries.count)
      }
    }

    private mutating func compact(_ summary: String?, id: String, time: Date?) {
      turns.removeAll()
      if let summary {
        entries.append(TranscriptEntry(
          id: id, role: .system, text: summary, timestamp: time, kind: .compactionSummary
        ))
      }
      undoFloor = entries.count
    }

    private mutating func endTurn(_ record: [String: Any], time: Date?) {
      guard record["reason"] as? String == "completed", entries.count > turnStart, var answer = entries.last,
            answer.role == .assistant else { return }
      answer.timestamp = time ?? answer.timestamp
      if let duration = (record["durationMs"] as? NSNumber)?.intValue, duration >= 0 {
        answer.turnDurationMs = duration
      }
      entries[entries.count - 1] = answer
    }

    /// A slice can start after the turn being undone. Everything after the last compaction goes then: showing text
    /// the user removed is worse than showing less.
    private mutating func undo(_ count: Int) {
      guard count > 0 else { return }
      cut(to: count <= turns.count ? turns[turns.count - count] : undoFloor)
    }

    private mutating func cut(to index: Int) {
      entries.removeSubrange(min(index, entries.count)...)
      openTools = openTools.filter { $0.value < index }
      turns.removeAll { $0 >= index }
      turnStart = min(turnStart, entries.count)
    }

    private mutating func append(event: [String: Any], id: String, time: Date?) {
      let uuid = (event["uuid"] as? String).flatMap { $0.isEmpty || $0.utf8.count > 128 ? nil : $0 } ?? id
      switch event["type"] as? String {
      case "content.part":
        guard let part = event["part"] as? [String: Any], part["type"] as? String == "text",
              let text = GeminiParsers.cleanText(part["text"] as? String) else { return }
        entries.append(TranscriptEntry(id: uuid, role: .assistant, text: text, timestamp: time))
      case "tool.call":
        guard let call = event["toolCallId"] as? String else { return }
        let arguments = event["args"] as? [String: Any]
          ?? (event["argsRaw"] as? String).flatMap { JSONLines.object(Data($0.utf8)) }
        appendTool(call, name: event["name"] as? String, arguments: arguments, id: uuid, time: time)
      case "tool.result":
        guard let call = event["toolCallId"] as? String, let result = event["result"] as? [String: Any]
        else { return }
        finish(call, output: KimiWire.text(result["output"]), failed: result["isError"] as? Bool ?? false, time: time)
      default:
        return
      }
    }

    private mutating func append(_ message: [String: Any], id: String, time: Date?) {
      let origin = message["origin"] as? [String: Any]
      switch message["role"] as? String {
      case "user" where origin?["kind"] as? String == "shell_command":
        appendShell(message, phase: origin?["phase"] as? String, id: id, time: time)
      case "user":
        guard let text = GeminiParsers.cleanText(KimiWire.userText(message, origin: origin)) else { return }
        entries.append(TranscriptEntry(id: id, role: .user, text: text, timestamp: time))
      case "assistant":
        // A forked session starts with copies of whole messages instead of loop events.
        if let text = GeminiParsers.cleanText(KimiWire.text(message["content"])) {
          entries.append(TranscriptEntry(id: id, role: .assistant, text: text, timestamp: time))
        }
        for (index, call) in (message["toolCalls"] as? [[String: Any]] ?? []).enumerated() {
          guard let callID = call["id"] as? String else { continue }
          let arguments = (call["arguments"] as? String).flatMap { JSONLines.object(Data($0.utf8)) }
          appendTool(
            callID, name: call["name"] as? String, arguments: arguments, id: "\(id):tool:\(index)", time: time
          )
        }
      case "tool":
        guard let call = message["toolCallId"] as? String else { return }
        finish(
          call, output: KimiWire.text(message["content"]), failed: message["isError"] as? Bool ?? false, time: time
        )
      default:
        return
      }
    }

    /// A command the user ran with `!`: one message with the command, the next with its output.
    private mutating func appendShell(_ message: [String: Any], phase: String?, id: String, time: Date?) {
      let text = KimiWire.text(message["content"]) ?? ""
      if phase == "input" {
        guard let command = KimiWire.element("bash-input", in: text) else { return }
        appendTool("shell", name: "Bash", arguments: ["command": command], id: id, time: time)
      } else {
        let output = ["bash-stdout", "bash-stderr"].compactMap { KimiWire.element($0, in: text) }
          .filter { !$0.isEmpty }.joined(separator: "\n")
        let failed = (message["origin"] as? [String: Any])?["isError"] as? Bool ?? false
        finish("shell", output: output, failed: failed, time: time)
      }
    }

    private mutating func appendTool(
      _ call: String, name: String?, arguments: [String: Any]?, id: String, time: Date?
    ) {
      let name = (name ?? "tool").oneLine(limit: 100)
      var entry = TranscriptEntry(
        id: id, role: .tool, text: KimiWire.toolSummary(arguments), toolName: name, timestamp: time
      )
      entry.toolFilePaths = KimiWire.filePaths(name: name, arguments: arguments)
      openTools[call] = entries.count
      entries.append(entry)
    }

    private mutating func finish(_ call: String, output: String?, failed: Bool, time: Date?) {
      guard let index = openTools.removeValue(forKey: call), entries.indices.contains(index) else { return }
      entries[index].toolResult = ToolResult(failed: failed, endedAt: time, output: output)
    }
  }

  // MARK: Fields

  /// `isUndoAnchorTurnPrompt` in `agent/undo/undoAnchor.ts`.
  private static func canUndo(_ prompt: [String: Any]) -> Bool {
    let trigger = prompt["trigger"] as? String
    if trigger == "continue"
      || (trigger == nil && prompt["promptId"] == nil && (prompt["input"] as? [Any])?.isEmpty == true)
    {
      return false
    }
    let origin = prompt["origin"] as? [String: Any]
    switch origin?["kind"] as? String {
    case nil, "user": return true
    case "skill_activation", "plugin_command": return origin?["trigger"] as? String == "user-slash"
    default: return false
    }
  }

  /// What the user typed; nil for the context Kimi adds itself under the user role (reminders, hook results,
  /// scheduled prompts and similar).
  private static func userText(_ message: [String: Any], origin: [String: Any]?) -> String? {
    func command(_ name: String, _ arguments: Any?) -> String {
      let arguments = arguments as? String ?? ""
      return "/" + name + (arguments.isEmpty ? "" : " " + arguments)
    }
    switch origin?["kind"] as? String {
    case nil, "user":
      let content = message["content"] as? [[String: Any]] ?? []
      return text(withoutSkills(content, activations: (origin?["skillActivations"] as? [Any])?.count ?? 0))
    case "skill_activation" where origin?["trigger"] as? String == "user-slash":
      return (origin?["skillName"] as? String).map { command($0, origin?["skillArgs"]) }
    case "plugin_command":
      guard let plugin = origin?["pluginId"] as? String, let name = origin?["commandName"] as? String
      else { return nil }
      return command(plugin + ":" + name, origin?["commandArgs"])
    default:
      return nil
    }
  }

  /// Kimi puts the text of skills named in a message before the message itself (`annotateBundledSkillParts`).
  private static func withoutSkills(_ content: [[String: Any]], activations: Int) -> [[String: Any]] {
    func source(_ part: [String: Any]) -> String? {
      (part["meta"] as? [String: Any])?["source"] as? String
    }
    if content.contains(where: { source($0) == "skill activation" }) {
      return content.filter { source($0) != "skill activation" }
    }
    var left = activations
    return content.filter { part in
      guard left > 0, part["type"] as? String == "text", source(part) == nil else { return true }
      left -= 1
      return false
    }
  }

  /// Text of a string or of a list of content parts. Media becomes a label; reasoning is left out.
  private static func text(_ content: Any?) -> String? {
    if let text = content as? String {
      return text
    }
    let parts = (content as? [[String: Any]] ?? []).compactMap { part -> String? in
      switch part["type"] as? String {
      case "text": part["text"] as? String
      case "image_url": "[image]"
      case "audio_url": "[audio]"
      case "video_url": "[video]"
      default: nil
      }
    }
    return parts.isEmpty ? nil : parts.joined(separator: "\n")
  }

  private static func compactionText(_ record: [String: Any]) -> String? {
    let summary = record["summary"]
    return GeminiParsers.cleanText(
      summary as? String ?? text((summary as? [String: Any])?["content"]) ?? record["contextSummary"] as? String
    )
  }

  /// The unescaped body of `<name>…</name>` in a `!` command message (`shellCommandService.ts`).
  private static func element(_ name: String, in text: String) -> String? {
    guard let open = text.range(of: "<\(name)>"),
          let close = text.range(of: "</\(name)>", range: open.upperBound ..< text.endIndex) else { return nil }
    return text[open.upperBound ..< close.lowerBound]
      .replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"")
      .replacing("&apos;", with: "'").replacing("&amp;", with: "&")
      .trimmingCharacters(in: .newlines)
  }

  /// The argument that names what a tool works on, never file contents.
  private static func toolSummary(_ arguments: [String: Any]?) -> String {
    let keys = ["command", "path", "pattern", "query", "url", "description", "skill", "name", "prompt"]
    let value = keys.lazy.compactMap { arguments?[$0] as? String }.first { !$0.isEmpty }
    return value?.oneLine(limit: 500) ?? ""
  }

  private static func filePaths(name: String, arguments: [String: Any]?) -> [String]? {
    guard ["Read", "Write", "Edit", "ReadMediaFile"].contains(name), let path = arguments?["path"] as? String,
          !path.isEmpty, path.utf8.count <= WireLimits.maxPathCharacters else { return nil }
    return [path]
  }
}
