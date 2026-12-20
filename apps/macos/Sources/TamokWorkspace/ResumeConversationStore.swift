import Darwin
import Foundation
import SQLite3
import TamokClient

/// First-class coding agents whose local conversation history Workspace can browse and resume.
nonisolated enum ResumableAgent: String, CaseIterable, Identifiable, Sendable {
  case claude
  case codex
  case gemini
  case opencode
  case pi

  var id: String {
    rawValue
  }

  var displayName: String {
    switch self {
    case .claude: "Claude"
    case .codex: "Codex"
    case .gemini: "Gemini"
    case .opencode: "OpenCode"
    case .pi: "Pi"
    }
  }

  var binaryName: String {
    self == .gemini ? "agy" : rawValue
  }

  var mark: AgentIdentity.Mark {
    switch self {
    case .claude: .claude
    case .codex: .codex
    case .gemini: .gemini
    case .opencode: .opencode
    case .pi: .pi
    }
  }

  func resumeArguments(for conversationID: String) -> [String] {
    switch self {
    case .claude, .gemini: ["--resume", conversationID]
    case .codex: ["resume", conversationID]
    case .opencode, .pi: ["--session", conversationID]
    }
  }

  func isValidID(_ value: String) -> Bool {
    if self == .opencode {
      return value.hasPrefix("ses") && value.utf8.count <= 128 && value.utf8.allSatisfy {
        (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0) || $0 == 45 || $0 == 95
      }
    }
    return UUID(uuidString: value) != nil
  }
}

/// One resumable local conversation found on disk across Claude Code, Codex, Antigravity, OpenCode, or Pi.
nonisolated struct ResumableConversation: Identifiable, Equatable, Sendable {
  let agent: ResumableAgent
  let conversationID: String
  let title: String
  let folder: String
  let updatedAt: Date

  var id: String {
    "\(agent.rawValue):\(conversationID)"
  }

  var folderName: String {
    URL(fileURLWithPath: folder).lastPathComponent
  }
}

/// Strictly read-only, bounded scanner for local conversation histories across all five first-class agents.
nonisolated struct ResumeConversationScanner: Sendable {
  let home: URL
  let maxPerAgent: Int

  init(home: URL = FileManager.default.homeDirectoryForCurrentUser, maxPerAgent: Int = 40) {
    self.home = home
    self.maxPerAgent = maxPerAgent
  }

  @concurrent func scan() async -> [ResumableConversation] {
    let deadline = ContinuousClock.now + .seconds(2)
    var items: [ResumableConversation] = []
    items += scanClaude(deadline: deadline)
    items += scanCodex(deadline: deadline)
    items += scanGemini()
    items += scanOpenCode()
    items += scanPi(deadline: deadline)
    var seen = Set<String>()
    return items
      .sorted { $0.updatedAt > $1.updatedAt }
      .filter { seen.insert($0.id).inserted }
  }

  func scanClaude(deadline: ContinuousClock.Instant = .now + .seconds(2)) -> [ResumableConversation] {
    let root = home.appending(path: ".claude/projects")
    return recentJSONL(under: root, limit: maxPerAgent, deadline: deadline).compactMap { file, modified in
      guard let head = readBounded(file, maxBytes: 128 * 1024, tail: false) else { return nil }
      let headObjects = parseJSONLines(head)
      guard let first = headObjects.first(where: { $0["cwd"] is String && $0["sessionId"] is String }),
            let cwd = first["cwd"] as? String, !cwd.isEmpty,
            let sessionID = first["sessionId"] as? String,
            ResumableAgent.claude.isValidID(sessionID)
      else { return nil }
      let tail = readBounded(file, maxBytes: 16 * 1024, tail: true) ?? Data()
      let title = extractTitle(from: parseJSONLines(tail)) ?? firstUserPrompt(in: headObjects) ?? "Claude conversation"
      return ResumableConversation(
        agent: .claude,
        conversationID: sessionID,
        title: cleanTitle(title),
        folder: cwd,
        updatedAt: modified
      )
    }
  }

  func scanCodex(deadline: ContinuousClock.Instant = .now + .seconds(2)) -> [ResumableConversation] {
    let indexTitles = readCodexIndexTitles()
    let root = home.appending(path: ".codex/sessions")
    return recentJSONL(under: root, limit: maxPerAgent, deadline: deadline).compactMap { file, modified in
      guard let head = readBounded(file, maxBytes: 128 * 1024, tail: false) else { return nil }
      let objects = parseJSONLines(head)
      guard let meta = objects.first(where: { $0["type"] as? String == "session_meta" })?["payload"] as? [String: Any],
            let cwd = meta["cwd"] as? String, !cwd.isEmpty,
            let sessionID = meta["id"] as? String,
            ResumableAgent.codex.isValidID(sessionID),
            (meta["source"] as? [String: Any])?["subagent"] == nil
      else { return nil }
      let title = indexTitles[sessionID] ?? firstUserPrompt(in: objects) ?? "Codex conversation"
      return ResumableConversation(
        agent: .codex,
        conversationID: sessionID,
        title: cleanTitle(title),
        folder: cwd,
        updatedAt: modified
      )
    }
  }

  func scanGemini() -> [ResumableConversation] {
    let file = home.appending(path: ".gemini/antigravity-cli/cache/conversation_metadata.json")
    guard let data = readBounded(file, maxBytes: 4 * 1024 * 1024, tail: false),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let map = root["conversations"] as? [String: [String: Any]]
    else { return [] }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let fallbackISO = ISO8601DateFormatter()
    var results: [ResumableConversation] = []
    for (key, entry) in map {
      guard ResumableAgent.gemini.isValidID(key),
            entry["is_internal"] as? Bool != true,
            let summary = entry["summary"] as? [String: Any],
            summary["Internal"] as? Bool != true,
            summary["Archived"] as? Bool != true,
            let folder = pickWorkspacePath(summary["WorkspaceURIs"] as? [String]) else { continue }
      let title = (summary["Title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Gemini conversation"
      let rawDate = (summary["UpdatedAt"] as? String) ?? (entry["last_modified_time"] as? String) ?? ""
      let date = iso.date(from: rawDate) ?? fallbackISO.date(from: rawDate) ?? .distantPast
      results.append(ResumableConversation(
        agent: .gemini,
        conversationID: key.lowercased(),
        title: cleanTitle(title),
        folder: folder,
        updatedAt: date
      ))
    }
    return Array(results.sorted { $0.updatedAt > $1.updatedAt }.prefix(maxPerAgent))
  }

  func scanOpenCode() -> [ResumableConversation] {
    let dbURL = home.appending(path: ".local/share/opencode/opencode.db")
    guard FileManager.default.fileExists(atPath: dbURL.path) else { return [] }
    var db: OpaquePointer?
    guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
          let db
    else {
      if let db {
        sqlite3_close(db)
      }
      return []
    }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 200)
    sqlite3_exec(db, "PRAGMA query_only = ON;", nil, nil, nil)
    let sql = """
    SELECT id, directory, title, time_updated FROM session_v2
    WHERE time_archived IS NULL ORDER BY time_updated DESC LIMIT ?;
    """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int(stmt, 1, Int32(maxPerAgent))
    var results: [ResumableConversation] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      guard let rawID = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }),
            let rawDir = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }),
            ResumableAgent.opencode.isValidID(rawID), !rawDir.isEmpty
      else { continue }
      let rawTitle = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
      let updatedMs = sqlite3_column_int64(stmt, 3)
      results.append(ResumableConversation(
        agent: .opencode,
        conversationID: rawID,
        title: cleanTitle(rawTitle ?? "OpenCode conversation"),
        folder: rawDir,
        updatedAt: Date(timeIntervalSince1970: Double(updatedMs) / 1000)
      ))
    }
    return results
  }

  func scanPi(deadline: ContinuousClock.Instant = .now + .seconds(2)) -> [ResumableConversation] {
    let root = home.appending(path: ".pi/agent/sessions")
    return recentJSONL(under: root, limit: maxPerAgent, deadline: deadline).compactMap { file, modified in
      guard let head = readBounded(file, maxBytes: 64 * 1024, tail: false) else { return nil }
      let objects = parseJSONLines(head)
      guard let header = objects.first(where: { $0["type"] as? String == "session" }),
            let id = header["id"] as? String, ResumableAgent.pi.isValidID(id),
            let cwd = header["cwd"] as? String, !cwd.isEmpty
      else { return nil }
      let title = firstUserPrompt(in: objects) ?? "Pi conversation · \(id.prefix(8))"
      return ResumableConversation(
        agent: .pi,
        conversationID: id,
        title: cleanTitle(title),
        folder: cwd,
        updatedAt: modified
      )
    }
  }
}

private nonisolated extension ResumeConversationScanner {
  func readCodexIndexTitles() -> [String: String] {
    let indexURL = home.appending(path: ".codex/session_index.jsonl")
    guard let data = readBounded(indexURL, maxBytes: 2 * 1024 * 1024, tail: true) else { return [:] }
    var map: [String: String] = [:]
    for obj in parseJSONLines(data) {
      if let id = obj["id"] as? String, let name = obj["thread_name"] as? String, !name.isEmpty {
        map[id] = name
      }
    }
    return map
  }

  func pickWorkspacePath(_ uris: [String]?) -> String? {
    guard let uris else { return nil }
    let paths = uris.compactMap { uri -> String? in
      guard let url = URL(string: uri), url.isFileURL else { return nil }
      return url.path
    }
    return paths.first(where: { !$0.contains("/.spawn-agent/") }) ?? paths.first
  }

  func recentJSONL(
    under root: URL, limit: Int, deadline: ContinuousClock.Instant
  ) -> [(URL, Date)] {
    guard let enumerator = FileManager.default.enumerator(
      at: root,
      includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else { return [] }
    var found: [(URL, Date)] = []
    var visited = 0
    while let url = enumerator.nextObject() as? URL, visited < 4000, ContinuousClock.now < deadline {
      visited += 1
      guard let values = try? url.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
      ]) else { continue }
      if values.isSymbolicLink == true || url.lastPathComponent == "subagents" {
        enumerator.skipDescendants()
        continue
      }
      if values.isRegularFile == true, url.pathExtension == "jsonl" {
        found.append((url, values.contentModificationDate ?? .distantPast))
      }
    }
    return Array(found.sorted { $0.1 > $1.1 }.prefix(limit))
  }

  func readBounded(_ url: URL, maxBytes: Int, tail: Bool) -> Data? {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
    let offset = tail ? max(0, info.st_size - off_t(maxBytes)) : 0
    do {
      try handle.seek(toOffset: UInt64(offset))
      guard var data = try handle.read(upToCount: maxBytes) else { return nil }
      if offset > 0, let newline = data.firstIndex(of: 10) {
        data = Data(data.suffix(from: data.index(after: newline)))
      }
      return data
    } catch { return nil }
  }

  func parseJSONLines(_ data: Data) -> [[String: Any]] {
    var result: [[String: Any]] = []
    for slice in data.split(separator: 10, omittingEmptySubsequences: true) where slice.count <= 256 * 1024 {
      if let obj = try? JSONSerialization.jsonObject(with: Data(slice)) as? [String: Any] {
        result.append(obj)
      }
    }
    return result
  }

  func extractTitle(from objects: [[String: Any]]) -> String? {
    objects.reversed().compactMap { obj in
      (obj["customTitle"] ?? obj["aiTitle"] ?? obj["title"]) as? String
    }.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
  }

  func firstUserPrompt(in objects: [[String: Any]]) -> String? {
    for obj in objects {
      if let msg = obj["message"] as? [String: Any], msg["role"] as? String == "user" {
        if let text = msg["content"] as? String, !text.isEmpty {
          return text
        }
        if let parts = msg["content"] as? [[String: Any]],
           let text = parts.compactMap({ $0["text"] as? String }).first(where: { !$0.isEmpty })
        {
          return text
        }
      }
      if let payload = obj["payload"] as? [String: Any], payload["role"] as? String == "user",
         let parts = payload["content"] as? [[String: Any]],
         let text = parts.compactMap({ $0["text"] as? String }).first(where: { !$0.isEmpty })
      {
        return text
      }
    }
    return nil
  }

  func cleanTitle(_ raw: String) -> String {
    let filtered = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    let single = String(String.UnicodeScalarView(filtered))
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    let clipped = single.count <= 120 ? single : String(single.prefix(119)) + "…"
    return clipped.isEmpty ? "Conversation" : clipped
  }
}
