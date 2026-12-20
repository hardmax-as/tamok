import Foundation
import TamokProtocol

/// Cursors cover a bounded sample of each file. Large transcripts retain their beginning and recent activity.
struct SearchTranscript {
  var id: UUID?
  var folder = ""
  var customTitle = ""
  var aiTitle = ""
  var firstPrompt = ""
  var messages: [String] = []
  var lastActivity: Date?
  var subagent = false
  var sampled = false

  static let sampleBytes = 1024 * 1024
  static let lineBytes = 512 * 1024
  static let messageBytes = 4096

  func resumableID(in file: URL) -> UUID? {
    guard let id, !subagent, file.deletingPathExtension().lastPathComponent.lowercased()
      .hasSuffix(id.uuidString.lowercased()) else { return nil }
    return id
  }

  static func read(_ file: BoundedFile.Opened, agent: StartAgent) -> Self? {
    var document = Self()
    if file.stat.size <= 2 * sampleBytes {
      guard let data = file.whole(maxBytes: 2 * sampleBytes) else { return nil }
      document.parse(data, agent: agent)
    } else {
      document.sampled = true
      guard let head = file.read(from: 0, count: sampleBytes),
            let tail = file.read(from: file.stat.size - UInt64(sampleBytes), count: sampleBytes) else { return nil }
      if let end = head.lastIndex(of: 10) {
        document.parse(head[..<end], agent: agent)
      }
      if let start = tail.firstIndex(of: 10) {
        document.parse(tail[(start + 1)...], agent: agent)
      }
    }
    return document
  }

  private mutating func parse(_ data: Data, agent: StartAgent) {
    // Scan native bytes so a single huge tool result can be skipped without copying or decoding it.
    data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
      guard var start = bytes.baseAddress else { return }
      let end = start + bytes.count
      while start < end, !Task.isCancelled {
        let newline = memchr(start, 10, end - start).map(UnsafeRawPointer.init) ?? end
        let count = newline - start
        if count > Self.lineBytes {
          sampled = true
        }
        if count > 0, count <= Self.lineBytes, let row = JSONLines.object(Data(bytes: start, count: count)) {
          if agent == .claude {
            claude(row)
          } else {
            codex(row)
          }
        }
        if newline == end {
          break
        }
        start = newline + 1
      }
    }
  }

  private mutating func identity(_ raw: Any?, cwd: Any?) {
    guard id == nil, let value = raw as? String, let uuid = UUID(uuidString: value),
          let path = cwd as? String, path.hasPrefix("/"), path.utf8.count <= 1024,
          !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return }
    id = uuid
    folder = path
  }

  private mutating func claude(_ row: [String: Any]) {
    guard row["isSidechain"] as? Bool != true, row["isMeta"] as? Bool != true else { return }
    identity(row["sessionId"], cwd: row["cwd"])
    switch row["type"] as? String {
    case "attachment":
      if let entry = ClaudeParsers.queuedEntry(row, fallbackID: UUID().uuidString), entry.role == .user {
        append(entry.text, user: true, time: row["timestamp"])
      }
      return
    case "custom-title":
      if let value = row["customTitle"] as? String {
        customTitle = Self.capped(value, bytes: 256).oneLine(limit: 120)
      }
    case "ai-title":
      if let value = row["aiTitle"] as? String {
        aiTitle = Self.capped(value, bytes: 256).oneLine(limit: 120)
      }
    default: break
    }
    guard row["isCompactSummary"] as? Bool != true, let role = row["type"] as? String,
          role == "user" || role == "assistant", let message = row["message"] as? [String: Any] else { return }
    append(ClaudeParsers.plainText(message["content"]), user: role == "user", time: row["timestamp"])
  }

  private mutating func codex(_ row: [String: Any]) {
    guard let payload = row["payload"] as? [String: Any] else { return }
    if row["type"] as? String == "session_meta" {
      identity(payload["id"], cwd: payload["cwd"])
      subagent = payload["parent_thread_id"] is String || (payload["source"] as? [String: Any])?["subagent"] != nil
    }
    guard row["type"] as? String == "response_item", payload["type"] as? String == "message",
          let role = payload["role"] as? String, role == "user" || role == "assistant" else { return }
    append(CodexParsers.messageText(payload["content"]), user: role == "user", time: row["timestamp"])
  }

  private mutating func append(_ raw: String?, user: Bool, time: Any?) {
    guard let raw, let visible = ClaudeParsers.visibleText(Self.capped(raw, bytes: Self.messageBytes)),
          !visible.utf8.contains(0) else { return }
    if raw.utf8.count > Self.messageBytes {
      sampled = true
    }
    if firstPrompt.isEmpty, user {
      firstPrompt = visible.oneLine(limit: 120)
    }
    messages.append(visible)
    if let date = ISODate.parse(time) {
      lastActivity = max(lastActivity ?? date, date)
    }
  }

  static func capped(_ text: String, bytes: Int) -> String {
    var prefix = text.utf8.prefix(bytes)
    while !prefix.isEmpty {
      if let value = String(bytes: prefix, encoding: .utf8) {
        return value
      }
      prefix = prefix.dropLast()
    }
    return ""
  }
}
