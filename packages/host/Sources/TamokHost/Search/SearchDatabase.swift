#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
#if canImport(SQLite3)
  import SQLite3
#endif

/// Connection and statements live only for a single serialized index operation.
final class SearchDatabase {
  enum Failure: Error { case unavailable }
  #if canImport(SQLite3)
    private let handle: OpaquePointer

    init(_ url: URL) throws {
      // SQLite otherwise creates the index with the process umask. Refuse a symlink or non-regular node.
      let directory = url.deletingLastPathComponent()
      guard let root = FileAccessPolicy.realPath(directory.deletingLastPathComponent().path) else {
        throw Failure.unavailable
      }
      let folder = open(directory.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
      guard folder >= 0 else { throw Failure.unavailable }
      defer { close(folder) }
      let fd = openat(folder, url.lastPathComponent, O_CREAT | O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw Failure.unavailable }
      defer { close(fd) }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.unavailable }
      var db: OpaquePointer?
      let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW
      // SQLITE_OPEN_NOFOLLOW also rejects the system /var symlink. Canonicalize only the configured parent.
      let path = root + "/" + directory.lastPathComponent + "/" + url.lastPathComponent
      guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
        sqlite3_close(db)
        throw Failure.unavailable
      }
      handle = db
      try execute("PRAGMA temp_store=MEMORY")
      try execute("""
      CREATE TABLE IF NOT EXISTS files(
        path TEXT PRIMARY KEY, cursor TEXT, agent TEXT, session TEXT, folder TEXT,
        worktree TEXT, project TEXT, messages INTEGER, activity REAL, catalogTitle TEXT, sampled INTEGER)
      """)
      try execute("CREATE VIRTUAL TABLE IF NOT EXISTS contents USING fts5(title, body)")
      var version = ""
      try rows("PRAGMA user_version") { version = $0[0] }
      if version == "0" {
        try transaction {
          try execute("DELETE FROM contents")
          try execute("DELETE FROM files")
          try execute("PRAGMA user_version=1")
        }
      }
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String, _ values: [String] = []) throws {
      try rows(sql, values) { _ in }
    }

    func rows(_ sql: String, _ values: [String] = [], read: ([String]) -> Void) throws {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw Failure.unavailable }
      defer { sqlite3_finalize(statement) }
      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      for (index, value) in values.enumerated() {
        guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, copy) == SQLITE_OK else {
          throw Failure.unavailable
        }
      }
      var rc = sqlite3_step(statement)
      while rc == SQLITE_ROW {
        read((0 ..< sqlite3_column_count(statement)).map {
          sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? ""
        })
        rc = sqlite3_step(statement)
      }
      guard rc == SQLITE_DONE else { throw Failure.unavailable }
    }

    func transaction(_ body: () throws -> Void) throws {
      try execute("BEGIN IMMEDIATE")
      do {
        try body()
        try execute("COMMIT")
      } catch {
        try? execute("ROLLBACK")
        throw error
      }
    }
  #else
    init(_ url: URL) throws {
      _ = url
      throw Failure.unavailable
    }

    func execute(_ sql: String, _ values: [String] = []) throws {
      _ = (sql, values)
      throw Failure.unavailable
    }

    func rows(_ sql: String, _ values: [String] = [], read: ([String]) -> Void) throws {
      _ = (sql, values, read)
      throw Failure.unavailable
    }

    func transaction(_ body: () throws -> Void) throws {
      _ = body
      throw Failure.unavailable
    }
  #endif
}
