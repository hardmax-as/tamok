import Foundation
#if canImport(SQLite3)
  import SQLite3
#endif

/// Orca's conversation ID and a provider's ID have separate namespaces. Only a unique local link can
/// select a transcript. A nonempty locator identifies a separate provider store. Tamok never follows it.
enum OrcaIdentity {
  static var database: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "Library/Application Support/Orca/agent-hooks/agent-identities.db")
  }

  struct Link: Hashable {
    let conversation: String
    let provider: String
  }

  #if canImport(SQLite3)
    private static func identityColumns(_ rows: OpaquePointer?) -> [String] {
      (0 ..< 3).compactMap { index -> String? in
        guard let raw = sqlite3_column_text(rows, Int32(index)) else { return nil }
        let length = Int(sqlite3_column_bytes(rows, Int32(index)))
        guard (1 ... 128).contains(length) else { return nil }
        return String(bytes: UnsafeBufferPointer(start: raw, count: length), encoding: .utf8)
      }
    }
  #endif

  static func links(at url: URL) -> [Link: String] {
    (try? OrcaIdentitySnapshot.read(url, using: readLinks)) ?? [:]
  }

  private static func readLinks(_ copy: URL) -> [Link: String] {
    #if canImport(SQLite3)
      var db: OpaquePointer?
      defer { sqlite3_close(db) }
      // SQLite can rebuild missing WAL sidecars here. This path belongs to our private snapshot.
      guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else {
        return [:]
      }
      var version: OpaquePointer?
      defer { sqlite3_finalize(version) }
      guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &version, nil) == SQLITE_OK,
            sqlite3_step(version) == SQLITE_ROW, sqlite3_column_int(version, 0) == 1 else { return [:] }
      // Limit scanning work even for a damaged or unexpectedly large database.
      sqlite3_progress_handler(db, 200_000, { _ in 1 }, nil)
      sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 64 * 1024)
      let query = """
      SELECT orca_session_id, agent, provider_session_id, locator = '' FROM provider_links
      WHERE execution_host = 'local' AND wsl_distro = '' LIMIT 4097
      """
      var rows: OpaquePointer?
      defer { sqlite3_finalize(rows) }
      guard sqlite3_prepare_v2(db, query, -1, &rows, nil) == SQLITE_OK else { return [:] }
      var candidates: [Link: Set<String>] = [:]
      var scoped = Set<Link>()
      var count = 0
      var step = sqlite3_step(rows)
      while step == SQLITE_ROW {
        count += 1
        guard count <= 4096 else { return [:] }
        defer { step = sqlite3_step(rows) }
        let values = identityColumns(rows)
        guard values.count == 3 else { return [:] }
        let key = Link(conversation: values[0], provider: values[1])
        if sqlite3_column_int(rows, 3) != 1 {
          scoped.insert(key)
        }
        candidates[key, default: []].insert(values[2])
      }
      guard step == SQLITE_DONE else { return [:] }
      for key in scoped {
        candidates[key] = nil
      }
      return candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
    #else
      _ = copy
      return [:]
    #endif
  }
}
