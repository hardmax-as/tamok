import Foundation
import TamokProtocol

/// The last persisted entry is the leaf Pi selects when reopening this file.
enum PiHistory {
  struct Header: Decodable, Equatable {
    let type: String
    let version: Int?
    let id: String
    let cwd: String
    let timestamp: String

    static func read(_ data: Data) -> Self? {
      guard let end = data.firstIndex(of: 10), end - data.startIndex <= 16 * 1024,
            let header = try? JSONDecoder().decode(Self.self, from: data[..<end]),
            header.type == "session", (1 ... 3).contains(header.version ?? 1), validID(header.id),
            header.cwd.hasPrefix("/"), header.cwd.utf8.count <= 4096,
            header.cwd.rangeOfCharacter(from: .controlCharacters) == nil, ISODate.parse(header.timestamp) != nil
      else { return nil }
      return header
    }
  }

  struct Node {
    let parent: Int?
    let id: String
    let entry: TranscriptEntry?
    let firstKept: String?
  }

  static func transcript(_ data: Data, header: Header, limit: Int, until deadline: ContinuousClock.Instant) throws
    -> [TranscriptEntry]
  {
    guard Header.read(data) == header, let headerEnd = data.firstIndex(of: 10) else { throw SourceError.notSupported }
    var tail = data[(headerEnd + 1)...]
    var nodes: [Node] = []
    var indices: [String: Int] = [:]
    while let newline = tail.firstIndex(of: 10) {
      let line = tail[..<newline]
      guard ContinuousClock.now < deadline, nodes.count < 32768, line.count <= 512 * 1024,
            let object = JSONLines.object(Data(line)), let type = object["type"] as? String, type != "session"
      else { throw SourceError.notSupported }
      let index = nodes.count
      let legacy = (header.version ?? 1) == 1
      let id = legacy ? String(index + 1) : object["id"] as? String
      guard let id, validID(id), indices[id] == nil else { throw SourceError.notSupported }
      let parent = try parentIndex(object, legacy: legacy, indices: indices)
      let kept = legacy ? (object["firstKeptEntryIndex"] as? Int)
        .map(String.init) : object["firstKeptEntryId"] as? String
      if type == "compaction", kept == nil {
        throw SourceError.notSupported
      }
      nodes.append(Node(
        parent: parent,
        id: id,
        entry: message(type, id, object),
        firstKept: type == "compaction" ? kept : nil
      ))
      indices[id] = index
      tail = tail[(newline + 1)...]
    }
    return try selected(nodes, limit: limit)
  }

  private static func parentIndex(_ obj: [String: Any], legacy: Bool, indices: [String: Int]) throws -> Int? {
    if legacy {
      return indices.isEmpty ? nil : indices.count - 1
    }
    if obj["parentId"] is NSNull {
      return nil
    }
    guard let id = obj["parentId"] as? String, let index = indices[id] else { throw SourceError.notSupported }
    return index
  }

  private static func selected(_ nodes: [Node], limit: Int) throws -> [TranscriptEntry] {
    var path: [Node] = []
    var current = nodes.last
    while let node = current {
      path.append(node)
      current = node.parent.map { nodes[$0] }
    }
    path.reverse()
    if let index = path.lastIndex(where: { $0.firstKept != nil }) {
      let summary = path[index]
      guard let kept = path[...index].firstIndex(where: { $0.id == summary.firstKept }) else {
        throw SourceError.notSupported
      }
      path = [summary] + path[kept ..< index] + path[(index + 1)...]
    }
    return Array(path.compactMap(\.entry).suffix(max(0, min(limit, 500))))
  }

  static func validID(_ id: String) -> Bool {
    !id.isEmpty && id.utf8.count <= 128 && id.rangeOfCharacter(from: .controlCharacters) == nil
  }

  private static func message(_ type: String, _ id: String, _ obj: [String: Any]) -> TranscriptEntry? {
    let role: TranscriptEntry.Role
    let content: Any?
    switch type {
    case "compaction", "branch_summary":
      role = .system
      content = obj["summary"]
    case "custom_message" where obj["display"] as? Bool == true:
      role = .system
      content = obj["content"]
    case "message":
      guard let message = obj["message"] as? [String: Any], let parsed = visibleMessage(message) else { return nil }
      (role, content) = parsed
    default: return nil
    }
    let text = (content as? String) ?? (content as? [[String: Any]])?.compactMap {
      $0["type"] as? String == "text" ? $0["text"] as? String : nil
    }.joined(separator: "\n")
    guard let text, !text.isEmpty else { return nil }
    // One grapheme can contain thousands of combining scalars; bound the encoded frame too.
    let scalars = text.unicodeScalars.prefix(WireLimits.maxTextCharacters)
    let capped = scalars.endIndex == text.endIndex ? text : String(scalars.dropLast()) + "…"
    return TranscriptEntry(
      id: id,
      role: role,
      text: capped,
      timestamp: ISODate.parse(obj["timestamp"]),
      kind: type == "compaction" ? .compactionSummary : nil
    )
  }

  private static func visibleMessage(_ message: [String: Any]) -> (TranscriptEntry.Role, Any?)? {
    switch message["role"] as? String {
    case "user": (.user, message["content"])
    case "assistant": (.assistant, message["content"])
    case "toolResult": (.tool, message["content"])
    case "bashExecution": (.tool, message["output"])
    case "custom", "hookMessage": message["display"] as? Bool == true ? (.system, message["content"]) : nil
    default: nil
    }
  }
}
