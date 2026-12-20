import Foundation
import TamokProtocol

/// Errors thrown when untrusted T3 Code local state breaks its expected schema.
public enum T3CodeSchemaError: Error, Equatable, Sendable {
  case malformedJSON
  case missingRequiredField(String)
  case invalidIdentifier(String)
}

/// One thread row read from T3 Code's `statev2.sqlite` (`orchestration_v2_projection_threads`) or
/// `state.sqlite` (`projection_threads`), joined with `projection_projects`.
public struct T3CodeThread: Equatable, Sendable {
  public var id: String
  public var projectId: String?
  public var title: String
  public var worktreePath: String?
  public var projectPath: String?
  public var branch: String?
  public var provider: String?
  public var model: String?
  public var status: String?
  public var settledOverride: Bool
  public var updatedAt: Date
  public var latestTurnId: String?
  public var preview: String?

  public init(
    id: String,
    projectId: String? = nil,
    title: String,
    worktreePath: String? = nil,
    projectPath: String? = nil,
    branch: String? = nil,
    provider: String? = nil,
    model: String? = nil,
    status: String? = nil,
    settledOverride: Bool = false,
    updatedAt: Date = Date(),
    latestTurnId: String? = nil,
    preview: String? = nil
  ) {
    self.id = id
    self.projectId = projectId
    self.title = title
    self.worktreePath = worktreePath
    self.projectPath = projectPath
    self.branch = branch
    self.provider = provider
    self.model = model
    self.status = status
    self.settledOverride = settledOverride
    self.updatedAt = updatedAt
    self.latestTurnId = latestTurnId
    self.preview = preview
  }
}

/// One message row from `projection_thread_messages`.
public struct T3CodeMessage: Equatable, Sendable {
  public var id: String
  public var threadId: String
  public var role: String
  public var text: String
  public var createdAt: Date?

  public init(id: String, threadId: String, role: String, text: String, createdAt: Date? = nil) {
    self.id = id
    self.threadId = threadId
    self.role = role
    self.text = text
    self.createdAt = createdAt
  }
}

/// In-memory snapshot of T3 Code threads and their bounded recent messages.
public struct T3CodeSnapshot: Equatable, Sendable {
  public var threads: [T3CodeThread]
  public var messagesByThread: [String: [T3CodeMessage]]

  public init(threads: [T3CodeThread], messagesByThread: [String: [T3CodeMessage]] = [:]) {
    self.threads = threads
    self.messagesByThread = messagesByThread
  }
}

/// Read-only parsers for T3 Code's `~/.t3/userdata/statev2.sqlite` (V2) and `state.sqlite` (V1).
public enum T3CodeParsers {
  public static let maxThreads = 500
  public static let maxMessagesPerThread = 200
  public static let maxMessageBytes = 16 * 1024
  public static let maxSnapshotJSONBytes = 2 * 1024 * 1024
  public static let maxIdentifierBytes = 128

  /// V2 projection query (`statev2.sqlite`: `orchestration_v2_projection_threads` + `projection_projects`).
  public static let threadsV2SQL = """
  SELECT
    t.thread_id AS thread_id,
    t.project_id AS project_id,
    t.title AS title,
    t.branch AS branch,
    t.worktree_path AS worktree_path,
    t.latest_turn_id AS latest_turn_id,
    t.updated_at AS updated_at,
    t.payload_json AS payload_json,
    p.workspace_root AS project_path
  FROM orchestration_v2_projection_threads t
  LEFT JOIN projection_projects p ON p.project_id = t.project_id
  ORDER BY t.updated_at DESC
  LIMIT 500
  """

  /// V1 projection query (`state.sqlite`: `projection_threads` + `projection_projects`).
  public static let threadsV1SQL = """
  SELECT
    t.thread_id AS thread_id,
    t.project_id AS project_id,
    t.title AS title,
    t.branch AS branch,
    t.worktree_path AS worktree_path,
    t.latest_turn_id AS latest_turn_id,
    t.updated_at AS updated_at,
    t.payload_json AS payload_json,
    p.workspace_root AS project_path
  FROM projection_threads t
  LEFT JOIN projection_projects p ON p.project_id = t.project_id
  ORDER BY t.updated_at DESC
  LIMIT 500
  """

  /// Bounded messages query (`projection_thread_messages`) for transcript previews.
  /// Caps message length in SQL so Linux `sqlite3 -json` stdout stays safely under the 512 KiB output cap.
  public static let messagesSQL = """
  SELECT
    message_id,
    thread_id,
    role,
    SUBSTR(text, 1, 16384) AS text,
    created_at
  FROM projection_thread_messages
  ORDER BY created_at DESC
  LIMIT 500
  """

  /// Resolves T3 Code's user data directory (`$T3_HOME/userdata`, `$T3CODE_DATA_DIR`, `~/.t3/userdata`,
  /// `~/.t3code/userdata`).
  public static func defaultDataDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL? {
    if let raw = environment["T3CODE_DATA_DIR"], !raw.isEmpty, raw.hasPrefix("/") {
      let url = URL(fileURLWithPath: raw)
      if FileManager.default.fileExists(atPath: url.path) {
        return url
      }
    }
    if let raw = environment["T3_HOME"], !raw.isEmpty, raw.hasPrefix("/") {
      let url = URL(fileURLWithPath: raw).appending(path: "userdata")
      if FileManager.default.fileExists(atPath: url.path) {
        return url
      }
    }
    for relative in [".t3/userdata", ".t3code/userdata"] {
      let candidate = home.appending(path: relative)
      if FileManager.default.fileExists(atPath: candidate.path) {
        return candidate
      }
    }
    return nil
  }

  public static func isValidIdentifier(_ text: String) -> Bool {
    guard !text.isEmpty, text.utf8.count <= maxIdentifierBytes, !text.hasPrefix("-") else { return false }
    return text.utf8.allSatisfy { byte in
      (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
        || byte == 0x2D || byte == 0x5F || byte == 0x2E || byte == 0x3A
    }
  }

  /// Parses thread rows from `threadsV2SQL` or `threadsV1SQL`. Fails loudly if `thread_id` or `updated_at` disappears.
  public static func parseThreadRows(_ rows: [[String: String?]]) throws -> [T3CodeThread] {
    var result: [T3CodeThread] = []
    for row in DiscoveryCoverage.bounded(rows, to: maxThreads) {
      guard let rawID = row["thread_id"] ?? nil else {
        throw T3CodeSchemaError.missingRequiredField("thread_id")
      }
      guard isValidIdentifier(rawID) else {
        throw T3CodeSchemaError.invalidIdentifier(rawID)
      }
      guard let rawUpdated = row["updated_at"] ?? nil, let updatedAt = ParadevParsers.parseTimestamp(rawUpdated) else {
        throw T3CodeSchemaError.missingRequiredField("updated_at")
      }
      let payload = parsePayload(row["payload_json"] ?? nil)
      let rawTitle = (row["title"] ?? nil) ?? payload.title
      let title = ParadevParsers.cleanText(rawTitle) ?? "T3 thread \(rawID.prefix(12))"
      let worktree = ParadevParsers.cleanPath((row["worktree_path"] ?? nil) ?? payload.worktreePath)
      let projectPath = ParadevParsers.cleanPath((row["project_path"] ?? nil) ?? payload.projectPath)
      let branch = ParadevParsers.cleanText((row["branch"] ?? nil) ?? payload.branch, limit: 120)
      let status = ParadevParsers.cleanText((row["status"] ?? nil) ?? payload.status, limit: 48)
      result.append(T3CodeThread(
        id: rawID,
        projectId: ParadevParsers.cleanText(row["project_id"] ?? nil, limit: 128),
        title: title,
        worktreePath: worktree,
        projectPath: projectPath,
        branch: branch,
        provider: cleanProvider((row["provider"] ?? nil) ?? payload.provider),
        model: ParadevParsers.cleanText((row["model"] ?? nil) ?? payload.model, limit: 80),
        status: status,
        settledOverride: payload.settledOverride,
        updatedAt: updatedAt,
        latestTurnId: ParadevParsers.cleanText(row["latest_turn_id"] ?? nil, limit: 128),
        preview: payload.preview
      ))
    }
    return result
  }

  /// Parses `projection_thread_messages` rows grouped by `thread_id` in chronological order.
  public static func parseMessageRows(_ rows: [[String: String?]]) throws -> [String: [T3CodeMessage]] {
    var grouped: [String: [T3CodeMessage]] = [:]
    for row in rows {
      guard let rawID = row["message_id"] ?? nil else {
        throw T3CodeSchemaError.missingRequiredField("message_id")
      }
      guard let threadId = row["thread_id"] ?? nil else {
        throw T3CodeSchemaError.missingRequiredField("thread_id")
      }
      guard let role = row["role"] ?? nil else {
        throw T3CodeSchemaError.missingRequiredField("role")
      }
      guard let rawText = row["text"] ?? nil else { continue }
      let text = String(rawText.prefix(maxMessageBytes)).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { continue }
      var bucket = grouped[threadId] ?? []
      guard bucket.count < maxMessagesPerThread else { continue }
      bucket.append(T3CodeMessage(
        id: rawID,
        threadId: threadId,
        role: role.lowercased(),
        text: text,
        createdAt: (row["created_at"] ?? nil).flatMap(ParadevParsers.parseTimestamp)
      ))
      grouped[threadId] = bucket
    }
    for (threadId, list) in grouped {
      grouped[threadId] = list.reversed()
    }
    return grouped
  }

  /// Converts T3 Code messages into Tamok `TranscriptEntry` records bounded by `limit`.
  public static func transcriptEntries(from messages: [T3CodeMessage], limit: Int) -> [TranscriptEntry] {
    let cappedLimit = max(1, min(limit, maxMessagesPerThread))
    return messages.suffix(cappedLimit).map { msg in
      let role: TranscriptEntry.Role = switch msg.role {
      case "user", "human": .user
      case "assistant", "agent", "model": .assistant
      case "tool": .tool
      case "system": .system
      default: .assistant
      }
      return TranscriptEntry(
        id: msg.id,
        role: role,
        text: msg.text,
        timestamp: msg.createdAt
      )
    }
  }

  /// Parses a scrubbed JSON state fixture (`{"threads":[...],"messages":[...]}`) using the same validation rules.
  public static func parseSnapshotJSON(_ data: Data) throws -> T3CodeSnapshot {
    guard data.count <= maxSnapshotJSONBytes,
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rawThreads = root["threads"] as? [[String: Any]]
    else {
      throw T3CodeSchemaError.malformedJSON
    }
    let threadRows = rawThreads.map(stringifyRow)
    let threads = try parseThreadRows(threadRows)
    let messagesByThread: [String: [T3CodeMessage]] = if let rawMessages = root["messages"] as? [[String: Any]] {
      try parseMessageRows(rawMessages.map(stringifyRow))
    } else {
      [:]
    }
    return T3CodeSnapshot(threads: threads, messagesByThread: messagesByThread)
  }

  /// Maps T3 Code thread state into Tamok's `SessionState`.
  public static func mapState(_ thread: T3CodeThread) -> SessionState {
    if thread.settledOverride {
      return .idle
    }
    switch (thread.status ?? "").lowercased() {
    case "waiting_approval", "permission", "needs_approval", "waiting_permission":
      return .needsYou(reason: .permission)
    case "waiting_input", "needs_input", "question", "blocked":
      return .needsYou(reason: .question)
    case "running", "working", "streaming", "in_progress", "active":
      return .working
    case "error", "failed":
      return .failed
    case "done", "completed":
      return .done
    default:
      return .idle
    }
  }
}

private extension T3CodeParsers {
  struct PayloadFields {
    var title: String?
    var worktreePath: String?
    var projectPath: String?
    var branch: String?
    var provider: String?
    var model: String?
    var status: String?
    var settledOverride = false
    var preview: String?
  }

  static func parsePayload(_ raw: String?) -> PayloadFields {
    guard let raw, !raw.isEmpty, raw.utf8.count <= 64 * 1024,
          let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
    else {
      return PayloadFields()
    }
    return PayloadFields(
      title: obj["title"] as? String,
      worktreePath: (obj["worktreePath"] ?? obj["worktree_path"]) as? String,
      projectPath: (obj["projectPath"] ?? obj["workspaceRoot"]) as? String,
      branch: obj["branch"] as? String,
      provider: (obj["provider"] ?? obj["agent"]) as? String,
      model: obj["model"] as? String,
      status: (obj["status"] ?? obj["sessionStatus"]) as? String,
      settledOverride: (obj["settledOverride"] as? Bool) ?? false,
      preview: ParadevParsers.cleanText((obj["preview"] ?? obj["lastMessagePreview"]) as? String)
    )
  }

  static func stringifyRow(_ item: [String: Any]) -> [String: String?] {
    var row: [String: String?] = [:]
    for (key, value) in item {
      if value is NSNull {
        row[key] = nil
      } else if let str = value as? String {
        row[key] = str
      } else if let num = value as? NSNumber {
        row[key] = num.stringValue
      } else if let dict = value as? [String: Any],
                let encoded = try? JSONSerialization.data(withJSONObject: dict),
                let str = String(bytes: encoded, encoding: .utf8)
      {
        row[key] = str
      }
    }
    return row
  }

  static func cleanProvider(_ raw: String?) -> String? {
    guard let value = ParadevParsers.cleanText(raw, limit: 32)?.lowercased() else { return nil }
    switch value {
    case "claude", "claude-code", "anthropic": return "claude"
    case "codex", "openai": return "codex"
    case "gemini", "google": return "gemini"
    default: return value
    }
  }
}
