import Foundation
import TamokProtocol
#if canImport(SQLite3)
  import SQLite3
#endif

/// An active turn can write enough output to push its turn_context beyond the bounded rollout tail.
enum CodexThreadModel {
  static func read(base: URL, rollout: String) -> SessionModel? {
    #if canImport(SQLite3)
      guard let id = CodexParsers.threadID(fromRolloutName: URL(fileURLWithPath: rollout).lastPathComponent)
      else { return nil }
      var db: OpaquePointer?
      let result = sqlite3_open_v2(base.appending(path: "state_5.sqlite").path, &db, SQLITE_OPEN_READONLY, nil)
      defer { sqlite3_close(db) }
      guard result == SQLITE_OK else { return nil }

      let query = """
      SELECT model, reasoning_effort FROM threads
      WHERE id = ? AND rollout_path = ? AND length(CAST(model AS BLOB)) BETWEEN 1 AND 128
      """
      var statement: OpaquePointer?
      defer { sqlite3_finalize(statement) }
      guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
      return id.withCString { thread in
        rollout.withCString { path in
          defer { sqlite3_clear_bindings(statement) }
          guard sqlite3_bind_text(statement, 1, thread, -1, nil) == SQLITE_OK,
                sqlite3_bind_text(statement, 2, path, -1, nil) == SQLITE_OK,
                sqlite3_step(statement) == SQLITE_ROW,
                let name = identifier(statement, column: 0) else { return nil }
          // The row has no model-specific timestamp. Only a fresh turn or terminal notice can confirm a switch.
          let effort = identifier(statement, column: 1)
          return SessionModel(name: name, effort: effort == "default" ? nil : effort)
        }
      }
    #else
      _ = (base, rollout)
      return nil
    #endif
  }

  #if canImport(SQLite3)
    private static func identifier(_ statement: OpaquePointer?, column: Int32) -> String? {
      guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
            (1 ... ModelChange.maxNameBytes).contains(Int(sqlite3_column_bytes(statement, column))),
            let bytes = sqlite3_column_text(statement, column) else { return nil }
      let buffer = UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, column)))
      guard let value = String(bytes: buffer, encoding: .utf8), ModelChange.validName(value) else { return nil }
      return value
    }
  #endif
}
