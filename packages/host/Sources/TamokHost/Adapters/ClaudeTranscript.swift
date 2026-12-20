import Foundation
import TamokProtocol

/// Claude Code transcript JSONL → `TranscriptEntry` (split from ClaudeCode.swift).
extension ClaudeParsers {
  /// Transcript JSONL → entries: user and assistant text, `tool_use` as `.tool`, the compaction
  /// summary as a `.system` entry of kind `.compactionSummary`, messages still waiting in Claude Code's queue as
  /// `.user`/`.queued` (ClaudeQueue.swift), and queued messages Claude read during a turn (`attachment`/
  /// `queued_command`): the user's own as `.user`, other sessions' as `.system`/`.peerMessage`, background task notices
  /// not at all. Skips `isMeta`, sidechain lines, standalone result rows, thinking, and text that starts with `<`
  /// (command wrappers, system reminders). A queued message that later arrives as an ordinary user message is shown
  /// once. Returns the last `limit` entries. `includeSidechain` keeps sidechain lines: a subagent's own file (TAM-47)
  /// has nothing else.
  public static func transcript(
    _ data: Data,
    limit: Int,
    includeSidechain: Bool = false,
    startingAt start: UInt64 = 0,
    includesStart: Bool? = nil
  ) -> [TranscriptEntry] {
    var entries: [TranscriptEntry] = []
    var queue = ClaudeQueue(includesStart: includesStart ?? (start == 0))
    let records = TranscriptRecord.records(data, startingAt: start)
    let results = toolResults(records.map(\.object), includeSidechain: includeSidechain)
    var answer: Int?
    for record in records {
      let line = record.object
      if line["type"] as? String == "queue-operation" {
        if let queued = queue.apply(line) {
          entries.append(queued)
        }
        continue
      }
      if line["type"] as? String == "system", line["subtype"] as? String == "turn_duration" {
        guard includeSidechain || line["isSidechain"] as? Bool != true else { continue }
        if let answer {
          entries[answer].recordTurnEnd(timestamp: line["timestamp"], milliseconds: line["durationMs"])
        }
        answer = nil
        continue
      }
      for entry in transcriptEntries(
        line,
        includeSidechain: includeSidechain,
        results: results,
        fallbackID: record.fallbackID
      ) {
        if entry.kind == nil || entry.kind == .compactionSummary {
          answer = entry.role == .assistant ? entries.count : nil
        }
        entries.append(entry)
      }
    }
    entries.removeAll { queue.gone.contains($0.id) }
    return Array(ClaudeQueue.settled(droppingDeliveredQueued(entries)).suffix(max(0, limit)))
  }

  /// Carry a delivered queued message's original position and time into the transcript. The delivery
  /// record can arrive after newer messages, even though the queue records show the original order.
  static func droppingDeliveredQueued(_ entries: [TranscriptEntry]) -> [TranscriptEntry] {
    var queued: [String: [Int]] = [:]
    var consumed: [String: Int] = [:]
    var rows = entries.map(Optional.some)
    for (index, entry) in entries.enumerated() where entry.role == .user {
      if entry.kind == .queued {
        queued[entry.text, default: []].append(index)
      } else if entry.kind == nil {
        let used = consumed[entry.text, default: 0]
        guard let candidates = queued[entry.text], used < candidates.count else { continue }
        let position = candidates[used]
        consumed[entry.text] = used + 1
        var delivered = entry
        delivered.id = entries[position].id
        delivered.timestamp = entries[position].timestamp ?? entry.timestamp
        rows[position] = delivered
        rows[index] = nil
      }
    }
    return rows.compactMap(\.self)
  }

  static func transcriptEntries(
    _ line: [String: Any],
    includeSidechain: Bool = false,
    results: Results = Results(), fallbackID: @autoclosure () -> String = UUID().uuidString
  ) -> [TranscriptEntry] {
    if line["type"] as? String == "attachment" {
      guard includeSidechain || line["isSidechain"] as? Bool != true,
            let queued = queuedEntry(line, fallbackID: fallbackID())
      else { return [] }
      if queued.role == .user, let attachment = line["attachment"] as? [String: Any],
         let blocks = attachment["prompt"] as? [[String: Any]],
         let photos = photoMessages(
           blocks, pasteIDs: attachment["imagePasteIds"] as? [Int], id: queued.id, timestamp: queued.timestamp,
           kind: .queued
         )
      {
        return photos
      }
      return [queued]
    }
    guard let type = line["type"] as? String, type == "user" || type == "assistant",
          line["isMeta"] as? Bool != true, includeSidechain || line["isSidechain"] as? Bool != true,
          let message = line["message"] as? [String: Any]
    else { return [] }
    let uuid = line["uuid"] as? String ?? fallbackID()
    let timestamp = ISODate.parse(line["timestamp"])
    if line["isCompactSummary"] as? Bool == true {
      guard let summary = visibleText(plainText(message["content"])) else { return [] }
      return [TranscriptEntry(id: uuid, role: .system, text: summary, timestamp: timestamp, kind: .compactionSummary)]
    }
    let role: TranscriptEntry.Role = type == "user" ? .user : .assistant
    if let text = message["content"] as? String {
      guard let clean = visibleText(text) else { return [] }
      return [TranscriptEntry(id: uuid, role: role, text: clean, timestamp: timestamp)]
    }
    guard let blocks = message["content"] as? [[String: Any]] else { return [] }
    if role == .user, let photos = photoMessages(
      blocks, pasteIDs: line["imagePasteIds"] as? [Int], id: uuid, timestamp: timestamp
    ) {
      return photos
    }
    return blockEntries(blocks, uuid: uuid, role: role, timestamp: timestamp, results: results)
  }

  /// Text blocks as entries of `role`; an assistant's `tool_use` blocks as `.tool` entries.
  static func blockEntries(
    _ blocks: [[String: Any]],
    uuid: String,
    role: TranscriptEntry.Role,
    timestamp: Date?,
    results: Results
  ) -> [TranscriptEntry] {
    var result: [TranscriptEntry] = []
    for (index, block) in blocks.enumerated() {
      let id = "\(uuid):\(index)"
      switch block["type"] as? String {
      case "text":
        if let clean = visibleText(block["text"] as? String) {
          result.append(TranscriptEntry(id: id, role: role, text: clean, timestamp: timestamp))
        }
      case "tool_use" where role == .assistant:
        let name = (block["name"] as? String ?? "tool").oneLine(limit: 100)
        let summary = toolSummary(block["input"])
        var entry = TranscriptEntry(id: id, role: .tool, text: summary, toolName: name, timestamp: timestamp)
        if ["Write", "Edit", "Read"].contains(name), let input = block["input"] as? [String: Any],
           let path = input["file_path"] as? String, !path.isEmpty, path.utf8.count <= WireLimits.maxPathCharacters
        {
          entry.toolFilePaths = [path]
        }
        entry.toolResult = (block["id"] as? String).flatMap { results.completed[$0] }
        result.append(entry)
      case "tool_result" where role == .user:
        // A bounded transcript tail can start after the call that produced this screenshot.
        guard let call = block["tool_use_id"] as? String, !results.calls.contains(call),
              let completion = results.completed[call], !completion.imageIDs.isEmpty else { continue }
        var entry = TranscriptEntry(id: id, role: .tool, text: "", toolName: "Tool", timestamp: timestamp)
        entry.toolResult = completion
        result.append(entry)
      default:
        continue
      }
    }
    return result
  }

  /// A message queued while the agent worked: the user's own (`origin.kind == "human"`) or another
  /// session's (`"peer"`). Background task notices and meta reminders are not shown.
  static func queuedEntry(_ line: [String: Any], fallbackID: @autoclosure () -> String) -> TranscriptEntry? {
    guard let attachment = line["attachment"] as? [String: Any],
          attachment["type"] as? String == "queued_command",
          attachment["isMeta"] as? Bool != true,
          let origin = (attachment["origin"] as? [String: Any])?["kind"] as? String,
          let text = visibleText(plainText(attachment["prompt"]))
    else { return nil }
    let id = line["uuid"] as? String ?? (attachment["delivery_id"] as? String) ?? fallbackID()
    let timestamp = ISODate.parse(attachment["timestamp"] ?? line["timestamp"])
    switch origin {
    case "human":
      return TranscriptEntry(id: id, role: .user, text: text, timestamp: timestamp, kind: .queued)
    case "peer":
      return TranscriptEntry(id: id, role: .system, text: text, timestamp: timestamp, kind: .peerMessage)
    default:
      return nil
    }
  }

  /// A string, or the joined `text` blocks of a content array.
  static func plainText(_ content: Any?) -> String? {
    if let text = content as? String {
      return text
    }
    guard let blocks = content as? [[String: Any]] else { return nil }
    let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
    return texts.isEmpty ? nil : texts.joined(separator: "\n")
  }

  /// Claude Code wraps pasted text in `<pasted_content id="…">…</pasted_content id="…">`, including a message the
  /// phone delivered as a paste while the agent worked. The text is the user's own, so it is shown without the
  /// wrapper; without this the leading `<` hid the whole message as system text.
  static func unwrappingPastes(_ text: String) -> String {
    text.replacingOccurrences(of: #"</?pasted_content(?: id="[^"]*")?>"#, with: "", options: .regularExpression)
  }

  /// Text shown to the user, or nil for empty and `<…>` system text. Capped.
  static func visibleText(_ text: String?) -> String? {
    guard let text else { return nil }
    let trimmed = unwrappingPastes(text).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("<") else { return nil }
    return WireLimits.truncate(trimmed, to: WireLimits.maxTextCharacters)
  }

  /// One line describing a tool call's input: the command, path, pattern or URL, never the full payload.
  static func toolSummary(_ input: Any?) -> String {
    guard let input = input as? [String: Any] else { return "" }
    for key in ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt", "skill"] {
      if let value = input[key] as? String, !value.isEmpty {
        return value.oneLine(limit: 500)
      }
    }
    return ""
  }
}
