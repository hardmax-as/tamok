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

/// Errors thrown by `ReadOnlySQLite` when an untrusted database cannot be read safely.
public enum ReadOnlySQLiteError: Error, Equatable, Sendable {
  case missing
  case rejected(String)
  case movingSnapshot
  case unavailable
  case queryFailed(String)
}

/// Safe, cross-platform read-only SQLite reader for external app state databases (`~/.paradev/local.db`,
/// `~/.t3/userdata/statev2.sqlite`).
///
/// Guarantees:
/// - Rejects symlinks (leaf and intermediate components beneath `root`), non-regular files, and files over `maxBytes`.
/// - Copies DB + optional `-wal` into a private `0o700` temp directory and checks inode/size/ctime stamps before and
///   after copying, so SQLite never creates `-shm`/`-wal` sidecars or mutates the external app's live directory.
/// - On macOS uses `SQLite3` (`SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW`, busy timeout, progress handler, length
/// cap).
/// - On Linux (`!canImport(SQLite3)`) falls back to `sqlite3 -readonly -json` via `CommandRunner` with strict timeouts.
public enum ReadOnlySQLite {
  public static let defaultMaxBytes = 32 * 1024 * 1024
  static let defaultColumnLimit = 256 * 1024

  private struct Stamp: Equatable {
    let inode: ino_t
    let device: dev_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init(_ info: stat) {
      inode = info.st_ino
      device = info.st_dev
      size = info.st_size
      let ctime = PlatformStat.changedTimestamp(info)
      seconds = ctime.seconds
      nanoseconds = ctime.nanoseconds
    }
  }

  private struct OpenedInput {
    let file: FileHandle
    let stamp: Stamp

    static func open(beneath root: URL, relativeComponents: [String], maxBytes: Int) throws -> Self? {
      guard let leaf = relativeComponents.last,
            !relativeComponents.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
      else {
        throw ReadOnlySQLiteError.rejected("invalid relative path")
      }
      let dirFlags = O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC
      var dirFD = PlatformC.open(root.path, dirFlags)
      if dirFD < 0 {
        if errno == ENOENT {
          return nil
        }
        throw ReadOnlySQLiteError.rejected("cannot open root directory safely")
      }
      defer { PlatformC.close(dirFD) }
      for component in relativeComponents.dropLast() {
        let nextFD = openat(dirFD, component, dirFlags)
        if nextFD < 0 {
          if errno == ENOENT {
            return nil
          }
          throw ReadOnlySQLiteError.rejected("rejected intermediate component")
        }
        PlatformC.close(dirFD)
        dirFD = nextFD
      }
      let fd = openat(dirFD, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      if fd < 0 {
        if errno == ENOENT {
          return nil
        }
        throw ReadOnlySQLiteError.rejected("rejected database file")
      }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
        throw ReadOnlySQLiteError.rejected("not a regular file")
      }
      guard info.st_size >= 0, Int64(info.st_size) <= Int64(maxBytes) else {
        throw ReadOnlySQLiteError.rejected("exceeds max bytes")
      }
      return Self(file: file, stamp: Stamp(info))
    }

    func copy(to url: URL) throws {
      let bytes = try file.read(upToCount: Int(stamp.size) + 1) ?? Data()
      guard bytes.count == stamp.size else { throw ReadOnlySQLiteError.movingSnapshot }
      try bytes.write(to: url)
    }
  }

  /// Copies `relativeComponents` beneath `root` (+ optional `-wal`) into a private `0o700` temp directory and
  /// hands the snapshot path to `body`. Throws `.missing` if the database does not exist.
  static func withSnapshot<T: Sendable>(
    beneath root: URL,
    relativeComponents: [String],
    maxBytes: Int = defaultMaxBytes,
    _ body: @Sendable (URL, Bool) async throws -> T
  ) async throws -> T {
    guard let database = try OpenedInput.open(
      beneath: root, relativeComponents: relativeComponents, maxBytes: maxBytes
    ) else {
      throw ReadOnlySQLiteError.missing
    }
    let leaf = relativeComponents[relativeComponents.count - 1]
    let parent = Array(relativeComponents.dropLast())
    let journalComponents = parent + [leaf + "-journal"]
    let walComponents = parent + [leaf + "-wal"]
    guard try rollbackJournalIsInactive(beneath: root, components: journalComponents, maxBytes: maxBytes) else {
      throw ReadOnlySQLiteError.movingSnapshot
    }
    let wal = try OpenedInput.open(beneath: root, relativeComponents: walComponents, maxBytes: maxBytes)

    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(path: "tamok-sqlite-" + UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: folder) }
    guard let canonical = FileAccessPolicy.realPath(folder.path) else {
      throw ReadOnlySQLiteError.rejected("cannot canonicalize temp folder")
    }
    let copyURL = URL(fileURLWithPath: canonical + "/snapshot.sqlite")
    try database.copy(to: copyURL)
    if let wal {
      try wal.copy(to: URL(fileURLWithPath: canonical + "/snapshot.sqlite-wal"))
    }
    guard try OpenedInput.open(beneath: root, relativeComponents: relativeComponents, maxBytes: maxBytes)?.stamp
      == database.stamp,
      try OpenedInput.open(beneath: root, relativeComponents: walComponents, maxBytes: maxBytes)?.stamp
      == wal?.stamp,
      try rollbackJournalIsInactive(beneath: root, components: journalComponents, maxBytes: maxBytes)
    else {
      throw ReadOnlySQLiteError.movingSnapshot
    }
    return try await body(copyURL, wal != nil)
  }

  private static func rollbackJournalIsInactive(beneath root: URL, components: [String], maxBytes: Int) throws -> Bool {
    guard let journal = try OpenedInput.open(beneath: root, relativeComponents: components, maxBytes: maxBytes),
          journal.stamp.size > 0 else { return true }
    let header = try journal.file.read(upToCount: 8)
    return header?.count == 8 && header?.allSatisfy { $0 == 0 } == true
  }

  private struct QuerySpec {
    let copyURL: URL
    let hasWAL: Bool
    let sql: String
    let limit: Int
  }

  /// Executes a read-only SELECT query on a private snapshot copy and returns column-keyed rows.
  static func queryRows(
    at copyURL: URL,
    hasWAL: Bool,
    sql: String,
    limit: Int,
    runner: any CommandRunner = ProcessCommandRunner(),
    sqliteCLI: String? = ExecutableLocator.find("sqlite3")
  ) async throws -> [[String: String?]] {
    let spec = QuerySpec(copyURL: copyURL, hasWAL: hasWAL, sql: sql, limit: limit)
    #if canImport(SQLite3)
      _ = (runner, sqliteCLI)
      return try queryWithSQLite3(spec)
    #else
      return try await queryWithCLI(spec, runner: runner, sqliteCLI: sqliteCLI)
    #endif
  }

  /// Percent-encodes a local file path for SQLite URI syntax (`?`, `#`, `%`) and returns
  /// `file:<path>?mode=ro&immutable=1`.
  static func immutableFileURI(for path: String) -> String {
    var encoded = ""
    encoded.reserveCapacity(path.count + 16)
    for scalar in path.unicodeScalars {
      switch scalar {
      case "%": encoded.append("%25")
      case "?": encoded.append("%3F")
      case "#": encoded.append("%23")
      default: encoded.unicodeScalars.append(scalar)
      }
    }
    return "file:\(encoded)?mode=ro&immutable=1"
  }

  #if canImport(SQLite3)
    private static func openSQLite3(at copyURL: URL, hasWAL: Bool) throws -> OpaquePointer {
      var db: OpaquePointer?
      let target = hasWAL ? copyURL.path : immutableFileURI(for: copyURL.path)
      let openFlags: Int32 = hasWAL
        ? (SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW)
        : (SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW)
      guard sqlite3_open_v2(target, &db, openFlags, nil) == SQLITE_OK, let handle = db else {
        sqlite3_close(db)
        throw ReadOnlySQLiteError.queryFailed("open failed")
      }
      sqlite3_busy_timeout(handle, 1000)
      sqlite3_progress_handler(handle, 500_000, { _ in 1 }, nil)
      sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, Int32(defaultColumnLimit))
      if hasWAL {
        _ = sqlite3_exec(handle, "PRAGMA query_only = ON", nil, nil, nil)
      }
      return handle
    }

    private static func queryWithSQLite3(_ spec: QuerySpec) throws -> [[String: String?]] {
      let db = try openSQLite3(at: spec.copyURL, hasWAL: spec.hasWAL)
      defer { sqlite3_close(db) }
      var statement: OpaquePointer?
      defer { sqlite3_finalize(statement) }
      guard sqlite3_prepare_v2(db, spec.sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        let message = sqlite3_errmsg(db).map { String(cString: $0) } ?? "prepare failed"
        throw ReadOnlySQLiteError.queryFailed(message)
      }
      let colCount = Int(sqlite3_column_count(statement))
      let names = (0 ..< colCount).map { idx -> String in
        sqlite3_column_name(statement, Int32(idx)).map { String(cString: $0) } ?? "col_\(idx)"
      }
      var rows: [[String: String?]] = []
      var step = sqlite3_step(statement)
      while step == SQLITE_ROW {
        guard rows.count < spec.limit else { break }
        var row: [String: String?] = Dictionary(minimumCapacity: colCount)
        for index in 0 ..< colCount {
          let col = Int32(index)
          if sqlite3_column_type(statement, col) == SQLITE_NULL {
            row[names[index]] = nil
          } else if let raw = sqlite3_column_text(statement, col) {
            let length = min(Int(sqlite3_column_bytes(statement, col)), defaultColumnLimit)
            row[names[index]] = String(bytes: UnsafeBufferPointer(start: raw, count: length), encoding: .utf8)
          } else {
            row[names[index]] = nil
          }
        }
        rows.append(row)
        step = sqlite3_step(statement)
      }
      guard step == SQLITE_DONE || (step == SQLITE_ROW && rows.count == spec.limit) else {
        throw ReadOnlySQLiteError.queryFailed("step failed (\(step))")
      }
      return rows
    }
  #else
    private static func queryWithCLI(
      _ spec: QuerySpec, runner: any CommandRunner, sqliteCLI: String?
    ) async throws -> [[String: String?]] {
      guard let cli = sqliteCLI else { throw ReadOnlySQLiteError.unavailable }
      let args: [String] = if spec.hasWAL {
        ["-cmd", "PRAGMA query_only = ON", "-json", spec.copyURL.path, spec.sql]
      } else {
        ["-readonly", "-json", immutableFileURI(for: spec.copyURL.path), spec.sql]
      }
      let request = CommandRequest(
        cli, args, timeout: .seconds(3), maxOutputBytes: 512 * 1024
      )
      let result = try await runner.run(request)
      guard result.status == 0, !result.truncated else {
        throw ReadOnlySQLiteError.queryFailed("sqlite3 exited \(result.status)")
      }
      if result.stdout.isEmpty {
        return []
      }
      guard let json = try? JSONSerialization.jsonObject(with: result.stdout) as? [[String: Any]] else {
        throw ReadOnlySQLiteError.queryFailed("malformed sqlite3 json")
      }
      return json.prefix(spec.limit).map { object in
        var row: [String: String?] = [:]
        for (key, value) in object {
          if value is NSNull {
            row[key] = nil
          } else if let str = value as? String {
            row[key] = str
          } else if let num = value as? NSNumber {
            row[key] = num.stringValue
          }
        }
        return row
      }
    }
  #endif
}
