import Foundation
import TamokProtocol

/// Google Antigravity (`agy`) transcript JSONL → `TranscriptEntry`.
extension GeminiParsers {
  /// Parses `USER_INPUT`, `PLANNER_RESPONSE` (text and `tool_calls`), and `GENERIC` (tool results) entries.
  /// Skips `SYSTEM_MESSAGE`, thinking traces and empty rows. Returns the last `limit` entries.
  public static func transcript(_ data: Data, limit: Int) -> [TranscriptEntry] {
    guard limit > 0 else { return [] }
    var entries: [TranscriptEntry] = []
    var pendingTools: [Int] = []
    for (lineIndex, line) in JSONLines.objects(data).enumerated() {
      let step = (line["step_index"] as? NSNumber)?.intValue ?? lineIndex
      let timestamp = parseDate(line["created_at"])
      appendLine(line, step: step, timestamp: timestamp, entries: &entries, pendingTools: &pendingTools)
    }
    return Array(entries.suffix(limit))
  }

  private static func appendLine(
    _ line: [String: Any],
    step: Int,
    timestamp: Date?,
    entries: inout [TranscriptEntry],
    pendingTools: inout [Int]
  ) {
    switch line["type"] as? String {
    case "USER_INPUT":
      pendingTools.removeAll()
      if let text = cleanUserText(line["content"] as? String) {
        entries.append(TranscriptEntry(id: "step-\(step)", role: .user, text: text, timestamp: timestamp))
      }
    case "PLANNER_RESPONSE":
      appendPlannerResponse(line, step: step, timestamp: timestamp, entries: &entries, pendingTools: &pendingTools)
    case "GENERIC":
      guard !pendingTools.isEmpty, (line["status"] as? String)?.uppercased() != "RUNNING" else { return }
      let toolIndex = pendingTools.removeFirst()
      entries[toolIndex].toolResult = toolResult(from: line, fallbackTimestamp: timestamp)
    default:
      break
    }
  }

  private static func appendPlannerResponse(
    _ line: [String: Any],
    step: Int,
    timestamp: Date?,
    entries: inout [TranscriptEntry],
    pendingTools: inout [Int]
  ) {
    pendingTools.removeAll()
    if let text = cleanText(line["content"] as? String) {
      entries.append(TranscriptEntry(id: "step-\(step)", role: .assistant, text: text, timestamp: timestamp))
    }
    guard let calls = line["tool_calls"] as? [[String: Any]] else { return }
    for (callIndex, call) in calls.enumerated() {
      let name = (call["name"] as? String ?? "tool").oneLine(limit: 100)
      let args = call["args"] as? [String: Any]
      var entry = TranscriptEntry(
        id: "step-\(step):tool:\(callIndex)",
        role: .tool,
        text: toolSummary(name: name, args: args),
        toolName: name,
        timestamp: timestamp
      )
      entry.toolFilePaths = toolFilePaths(name: name, args: args)
      pendingTools.append(entries.count)
      entries.append(entry)
    }
  }

  static func cleanText(_ text: String?) -> String? {
    guard let text else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return WireLimits.truncate(trimmed, to: WireLimits.maxTextCharacters)
  }

  /// Antigravity records what the user typed as `<USER_REQUEST>…</USER_REQUEST>`, followed by context blocks it
  /// adds itself (`<ADDITIONAL_METADATA>` with the local time, `<USER_SETTINGS_CHANGE>`, …). Returns only the typed
  /// text, so the chat bubble shows it and the phone can match it to the message it sent.
  static func cleanUserText(_ text: String?) -> String? {
    guard let text else { return nil }
    return cleanText(unwrapUserRequest(text))
  }

  static let requestOpen = "<USER_REQUEST>"
  static let requestClose = "</USER_REQUEST>"
  /// Context blocks Antigravity appends to a request. Without the request wrapper only these are removed, and only
  /// at the end of the text.
  static let knownContextTags: Set<String> = ["ADDITIONAL_METADATA", "USER_SETTINGS_CHANGE"]

  static func unwrapUserRequest(_ raw: String) -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasPrefix(requestOpen) else {
      return stripTrailingContextBlocks(text, anyTag: false)
    }
    let body = text.dropFirst(requestOpen.count)
    // The user's own text may mention the tags; the wrapper's closing tag is the last one.
    guard let close = body.range(of: requestClose, options: .backwards) else {
      // Truncated or malformed: no closing tag. Drop the opening tag and any known trailing context.
      return stripTrailingContextBlocks(String(body), anyTag: false)
    }
    let inner = String(body[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    let tail = stripTrailingContextBlocks(String(body[close.upperBound...]), anyTag: true)
    // Text after the wrapper that is not a context block is unexpected; keep it rather than lose words.
    return tail.isEmpty ? inner : inner + "\n" + tail
  }

  /// Removes `<TAG>…</TAG>` blocks from the end of `text`, one after another. A block must start on its own line.
  /// `anyTag` accepts any upper-case tag (used after the wrapper's closing tag, where only Antigravity writes);
  /// otherwise only `knownContextTags`.
  static func stripTrailingContextBlocks(_ text: String, anyTag: Bool) -> String {
    var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
    while let tag = trailingClosingTag(result), anyTag || knownContextTags.contains(tag), tag != "USER_REQUEST" {
      let closing = "</\(tag)>"
      let beforeClose = result.dropLast(closing.count)
      guard let open = beforeClose.range(of: "<\(tag)>", options: .backwards),
            open.lowerBound == beforeClose.startIndex || beforeClose[beforeClose.index(before: open.lowerBound)] == "\n"
      else { break }
      result = String(beforeClose[..<open.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return result
  }

  /// The tag name of a `</TAG>` that ends `text`, when the name is upper-case letters, digits and underscores.
  private static func trailingClosingTag(_ text: String) -> String? {
    guard text.hasSuffix(">"), let start = text.range(of: "</", options: .backwards) else { return nil }
    let name = text[start.upperBound ..< text.index(before: text.endIndex)]
    guard let first = name.first, first.isASCII, first.isUppercase,
          name.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "_") })
    else { return nil }
    return String(name)
  }

  /// One-line summary of an Antigravity tool call's arguments, never the full file content.
  static func toolSummary(name: String, args: [String: Any]?) -> String {
    guard let args else { return "" }
    let preferredKeys: [String] = switch name {
    case "run_command":
      ["CommandLine", "toolSummary", "command"]
    case "read_file", "edit_file", "write_file":
      ["Path", "file_path", "path"]
    case "search_web":
      ["query", "url"]
    case "invoke_subagent":
      ["Role", "Prompt"]
    default:
      ["CommandLine", "Path", "command", "file_path", "path", "query", "url", "Prompt", "toolSummary", "Action"]
    }
    for key in preferredKeys {
      if let value = args[key] as? String, !value.isEmpty {
        return value.oneLine(limit: 500)
      }
    }
    return ""
  }

  static func toolFilePaths(name: String, args: [String: Any]?) -> [String]? {
    guard ["read_file", "edit_file", "write_file"].contains(name),
          let path = args?["Path"] as? String ?? args?["file_path"] as? String,
          !path.isEmpty, path.utf8.count <= WireLimits.maxPathCharacters
    else { return nil }
    return [path]
  }

  static func toolResult(from line: [String: Any], fallbackTimestamp: Date?) -> ToolResult {
    let status = (line["status"] as? String)?.uppercased()
    let errorText = (line["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let failed = status == "ERROR" || status == "FAILED" || (errorText?.isEmpty == false)
    let parsed = cleanGenericOutput(line["content"] as? String)
    let output = parsed.output ?? (errorText?.isEmpty == false ? errorText : nil)
    return ToolResult(
      failed: failed,
      endedAt: parsed.completedAt ?? fallbackTimestamp,
      output: output
    )
  }

  /// Strips Antigravity's leading `Created At:` / `Completed At:` headers from `GENERIC` tool outputs.
  static func cleanGenericOutput(_ content: String?) -> (completedAt: Date?, output: String?) {
    guard let content else { return (nil, nil) }
    var completedAt: Date?
    var lines = content.split(separator: "\n", omittingEmptySubsequences: false)[...]
    while let first = lines.first {
      if first.hasPrefix("Created At: ") {
        lines = lines.dropFirst()
      } else if first.hasPrefix("Completed At: ") {
        let raw = String(first.dropFirst("Completed At: ".count)).trimmingCharacters(in: .whitespaces)
        completedAt = parseDate(raw)
        lines = lines.dropFirst()
      } else {
        break
      }
    }
    let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return (completedAt, body.isEmpty ? nil : body)
  }
}
