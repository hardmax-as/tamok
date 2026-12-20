#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol
#if canImport(SQLite3)
  import SQLite3
#endif

/// The host supplies the foreground cwd. The phone supplies only an optional thread UUID.
extension CodexEnricher {
  func conversationPage(_ read: CodexConversationRead, cwd: String, limit: Int) throws -> CodexConversationPage {
    let rows = try indexedConversations(cwd: cwd, thread: read.thread)
    guard let thread = read.thread else {
      return CodexConversationPage(read: read, choices: rows.map(\.choice), entries: [])
    }
    guard rows.count == 1, let row = rows.first, row.choice.id == thread else { throw SourceError.stalePrompt }
    let fd = PlatformFile.openNoFollowAny(row.path, flags: O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw SourceError.stalePrompt }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
          let head = try handle.read(upToCount: 1024 * 1024), let end = head.firstIndex(of: 10),
          Self.isRootRollout(head[..<end], thread: thread, cwd: cwd)
    else { throw SourceError.stalePrompt }
    // Read the validated descriptor, including when the file at the indexed path gets replaced.
    let entries = transcript(handle: handle, size: UInt64(info.st_size), limit: limit)
    return CodexConversationPage(read: read, choices: [row.choice], entries: entries)
  }

  /// Match the raw identity fields before any display truncation or normalization.
  static func isRootRollout(_ head: Data, thread: UUID, cwd: String, requireUserThread: Bool = false) -> Bool {
    guard let object = JSONLines.object(head), object["type"] as? String == "session_meta",
          let meta = object["payload"] as? [String: Any], let id = meta["id"] as? String,
          UUID(uuidString: id) == thread, meta["cwd"] as? String == cwd else { return false }
    let source = meta["source"] as? [String: Any]
    let threadSource = meta["thread_source"]
    guard !requireUserThread || threadSource == nil || threadSource is NSNull || threadSource as? String == "user",
          source?["subAgent"] == nil, source?["subagent"] == nil else { return false }
    let parent = meta["parent_thread_id"]
    let path = meta["agent_path"]
    return (parent == nil || parent is NSNull)
      && (path == nil || path is NSNull || path as? String == "/root")
  }

  func transcript(handle: FileHandle, size: UInt64, limit: Int) -> [TranscriptEntry] {
    /// Each read ends at `size`, sampled on the descriptor: bytes appended since then are never read.
    func tail(_ budget: Int) -> Data? {
      let offset = size - min(size, UInt64(budget))
      guard (try? handle.seek(toOffset: offset)) != nil, let bytes = try? handle.read(upToCount: Int(size - offset)),
            UInt64(bytes.count) == size - offset else { return nil }
      guard offset > 0 else { return bytes }
      return bytes.firstIndex(of: 10).map { Data(bytes.suffix(from: $0 + 1)) } ?? Data()
    }
    // "Load earlier" reads a wider tail for one request and needs no second try (TranscriptReading.swift).
    let paging = TranscriptReading.tailBytes
    let budget = paging ?? configuration.transcriptTailBytes
    guard limit > 0, budget > 0, let data = tail(budget) else { return [] }
    TranscriptReading.report?.read(fileSize: size, budget: budget)
    let entries = CodexParsers.transcript(data, limit: limit, startingAt: size - UInt64(data.count))
    let ceiling = 16 * 1024 * 1024
    guard paging == nil, entries.count < limit, budget < ceiling, size > UInt64(budget),
          entries.isEmpty || data.count < budget / 2 || data.split(separator: 10)
            .contains(where: { $0.count > budget / 2 }),
          let extended = tail(min(4 * budget, ceiling)) else { return entries }
    return CodexParsers.transcript(extended, limit: limit, startingAt: size - UInt64(extended.count))
  }

  private struct IndexedConversation {
    var choice: CodexConversationPage.Choice
    var path: String
  }

  private func indexedConversations(cwd: String, thread: UUID?) throws -> [IndexedConversation] {
    #if canImport(SQLite3)
      let base = configuration.baseDirectory
      guard let directory = FileAccessPolicy.realPath(base.path) else { throw SourceError.stalePrompt }
      var db: OpaquePointer?
      let opened = sqlite3_open_v2(directory + "/state_5.sqlite", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
      defer { sqlite3_close(db) }
      guard opened == SQLITE_OK else { throw SourceError.commandFailed("Codex conversation index unavailable") }
      let query = """
      SELECT id, substr(title, 1, 120), updated_at, rollout_path FROM threads
      WHERE cwd = ?1 AND archived = 0 AND (agent_path IS NULL OR agent_path = '/root')
        AND length(CAST(id AS BLOB)) = 36 AND length(CAST(rollout_path AS BLOB)) BETWEEN 1 AND 4096
        \(thread == nil ? "" : "AND id = ?2")
      ORDER BY updated_at DESC, id LIMIT 32
      """
      var statement: OpaquePointer?
      defer { sqlite3_finalize(statement) }
      guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
        throw SourceError.commandFailed("Codex conversation index unavailable")
      }
      let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      guard sqlite3_bind_text(statement, 1, cwd, -1, copied) == SQLITE_OK else { throw SourceError.stalePrompt }
      if let thread, sqlite3_bind_text(statement, 2, thread.uuidString.lowercased(), -1, copied) != SQLITE_OK {
        throw SourceError.stalePrompt
      }
      let root = base.appending(path: "sessions").path + "/"
      let canonicalRoot = directory + "/sessions/"
      var result: [IndexedConversation] = []
      var step = sqlite3_step(statement)
      while step == SQLITE_ROW {
        defer { step = sqlite3_step(statement) }
        guard let rawID = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: rawID)),
              let rawPath = sqlite3_column_text(statement, 3) else { continue }
        let path = String(cString: rawPath)
        guard let prefix = [root, canonicalRoot].first(where: { path.hasPrefix($0) }) else { continue }
        let relative = String(path.dropFirst(prefix.count))
        guard relative.wholeMatch(of: /[0-9]{4}\/[0-9]{2}\/[0-9]{2}\/rollout-[A-Za-z0-9-]+\.jsonl/) != nil,
              CodexParsers.threadID(fromRolloutName: relative) == id.uuidString.lowercased() else { continue }
        let title = sqlite3_column_text(statement, 1).map { String(cString: $0).oneLine(limit: 120) } ?? ""
        let updated = Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 2)))
        result.append(.init(choice: .init(id: id, title: title, updatedAt: updated), path: canonicalRoot + relative))
      }
      guard step == SQLITE_DONE else { throw SourceError.commandFailed("Codex conversation index unavailable") }
      return result
    #else
      _ = (cwd, thread)
      throw SourceError.commandFailed("Codex conversation index unavailable")
    #endif
  }
}
