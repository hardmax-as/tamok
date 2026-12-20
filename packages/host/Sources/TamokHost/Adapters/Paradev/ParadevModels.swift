import Foundation
import TamokProtocol

/// Errors thrown when untrusted Paradev local state breaks its expected schema.
public enum ParadevSchemaError: Error, Equatable, Sendable {
  case malformedJSON
  case missingRequiredField(String)
  case invalidIdentifier(String)
}

/// One active workspace row read from Paradev's `local.db` (`workspaces` + `projects` + `worktrees` + `tasks`).
public struct ParadevWorkspace: Equatable, Sendable {
  public var id: String
  public var name: String
  public var projectName: String?
  public var mainRepoPath: String?
  public var worktreePath: String?
  public var branch: String?
  public var type: String
  public var isUnread: Bool
  public var updatedAt: Date
  public var taskTitle: String?
  public var taskStatus: String?
  public var taskStatusType: String?
  public var agentKind: String?
  public var agentSessionID: String?

  public init(
    id: String,
    name: String,
    projectName: String? = nil,
    mainRepoPath: String? = nil,
    worktreePath: String? = nil,
    branch: String? = nil,
    type: String = "worktree",
    isUnread: Bool = false,
    updatedAt: Date = Date(),
    taskTitle: String? = nil,
    taskStatus: String? = nil,
    taskStatusType: String? = nil,
    agentKind: String? = nil,
    agentSessionID: String? = nil
  ) {
    self.id = id
    self.name = name
    self.projectName = projectName
    self.mainRepoPath = mainRepoPath
    self.worktreePath = worktreePath
    self.branch = branch
    self.type = type
    self.isUnread = isUnread
    self.updatedAt = updatedAt
    self.taskTitle = taskTitle
    self.taskStatus = taskStatus
    self.taskStatusType = taskStatusType
    self.agentKind = agentKind
    self.agentSessionID = agentSessionID
  }
}

/// Parsed subset of `~/.paradev/app-state.json`.
public struct ParadevAppState: Equatable, Sendable {
  public struct AgentHint: Equatable, Sendable {
    public var agent: String?
    public var agentSessionID: String?
    public var status: String?
  }

  public var workspaceHints: [String: AgentHint]
  public var lastRunVersion: String?

  public init(workspaceHints: [String: AgentHint] = [:], lastRunVersion: String? = nil) {
    self.workspaceHints = workspaceHints
    self.lastRunVersion = lastRunVersion
  }
}

/// Read-only parsers for Paradev's `~/.paradev/local.db` and `~/.paradev/app-state.json`.
public enum ParadevParsers {
  public static let maxAppStateBytes = 2 * 1024 * 1024
  public static let maxWorkspaces = 500
  public static let maxIdentifierBytes = 128

  /// Verified SQL query against `~/.paradev/local.db` (`workspaces`, `projects`, `worktrees`, `tasks`).
  public static let workspacesSQL = """
  SELECT
    w.id AS id,
    w.name AS name,
    w.type AS type,
    w.branch AS branch,
    w.is_unread AS is_unread,
    w.deleting_at AS deleting_at,
    w.updated_at AS updated_at,
    w.last_opened_at AS last_opened_at,
    p.name AS project_name,
    p.main_repo_path AS main_repo_path,
    wt.path AS worktree_path,
    t.title AS task_title,
    t.status AS task_status,
    t.status_type AS task_status_type
  FROM workspaces w
  LEFT JOIN projects p ON p.id = w.project_id
  LEFT JOIN worktrees wt ON wt.id = w.worktree_id
  LEFT JOIN tasks t ON t.id = (
    SELECT t2.id FROM tasks t2
    WHERE t2.branch = w.branch AND t2.deleted_at IS NULL
    ORDER BY t2.updated_at DESC
    LIMIT 1
  )
  WHERE w.deleting_at IS NULL
  ORDER BY w.updated_at DESC
  LIMIT 500
  """

  /// Resolves Paradev's local state directory (`$PARADEV_HOME_DIR` / `$SUPERSET_HOME_DIR` / `~/.paradev` /
  /// `~/.superset`).
  public static func defaultHomeDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL? {
    for key in ["PARADEV_HOME_DIR", "SUPERSET_HOME_DIR"] {
      if let raw = environment[key], !raw.isEmpty, raw.hasPrefix("/") {
        let candidate = URL(fileURLWithPath: raw)
        if FileManager.default.fileExists(atPath: candidate.path) {
          return candidate
        }
      }
    }
    for folder in [".paradev", ".superset"] {
      let candidate = home.appending(path: folder)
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

  /// Parses SQLite rows from `workspacesSQL`. Fails loudly if required fields (`id`, `name`, `updated_at`) are absent.
  public static func parseSQLiteRows(
    _ rows: [[String: String?]],
    hints: [String: ParadevAppState.AgentHint] = [:]
  ) throws -> [ParadevWorkspace] {
    var result: [ParadevWorkspace] = []
    var seenIDs: Set<String> = []
    for row in DiscoveryCoverage.bounded(rows, to: maxWorkspaces) {
      if let deleting = row["deleting_at"] ?? nil, !deleting.isEmpty {
        continue
      }
      guard let rawID = row["id"] ?? nil else { throw ParadevSchemaError.missingRequiredField("id") }
      guard isValidIdentifier(rawID) else { throw ParadevSchemaError.invalidIdentifier(rawID) }
      guard seenIDs.insert(rawID).inserted else { continue }
      guard let rawName = row["name"] ?? nil else { throw ParadevSchemaError.missingRequiredField("name") }
      guard let rawUpdated = row["updated_at"] ?? nil, let updatedAt = parseTimestamp(rawUpdated) else {
        throw ParadevSchemaError.missingRequiredField("updated_at")
      }
      let hint = hints[rawID]
      let rawUnread = (row["is_unread"] ?? nil)?.lowercased()
      let isUnread = rawUnread == "1" || rawUnread == "true"
      result.append(ParadevWorkspace(
        id: rawID,
        name: cleanText(rawName) ?? rawID,
        projectName: cleanText(row["project_name"] ?? nil),
        mainRepoPath: cleanPath(row["main_repo_path"] ?? nil),
        worktreePath: cleanPath(row["worktree_path"] ?? nil),
        branch: cleanText(row["branch"] ?? nil, limit: 120),
        type: cleanText(row["type"] ?? nil, limit: 32) ?? "worktree",
        isUnread: isUnread,
        updatedAt: updatedAt,
        taskTitle: cleanText(row["task_title"] ?? nil),
        taskStatus: cleanText(row["task_status"] ?? nil, limit: 48),
        taskStatusType: cleanText(row["task_status_type"] ?? nil, limit: 48),
        agentKind: cleanAgent(hint?.agent ?? (row["agent"] ?? nil)),
        agentSessionID: cleanSessionID(hint?.agentSessionID ?? (row["agent_session_id"] ?? nil))
      ))
    }
    return result
  }

  /// Parses a scrubbed JSON workspace list fixture (`{"workspaces":[...]}` or `[...]`) with the same validation rules.
  public static func parseSnapshotJSON(
    _ data: Data,
    hints: [String: ParadevAppState.AgentHint] = [:]
  ) throws -> [ParadevWorkspace] {
    guard data.count <= maxAppStateBytes, let json = try? JSONSerialization.jsonObject(with: data) else {
      throw ParadevSchemaError.malformedJSON
    }
    let items: [[String: Any]]
    if let array = json as? [[String: Any]] {
      items = array
    } else if let obj = json as? [String: Any], let nested = obj["workspaces"] as? [[String: Any]] {
      items = nested
    } else {
      throw ParadevSchemaError.malformedJSON
    }
    let rows: [[String: String?]] = items.map { item in
      var row: [String: String?] = [:]
      for (key, value) in item {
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
    return try parseSQLiteRows(rows, hints: hints)
  }

  /// Parses `~/.paradev/app-state.json` (bounded, untrusted input) to extract per-workspace agent/session hints.
  public static func parseAppState(_ data: Data) throws -> ParadevAppState {
    guard data.count <= maxAppStateBytes,
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      throw ParadevSchemaError.malformedJSON
    }
    var hints: [String: ParadevAppState.AgentHint] = [:]
    if let sessions = root["v1AgentSessions"] as? [String: Any] {
      for (key, value) in sessions {
        guard let object = value as? [String: Any] else { continue }
        let workspaceID = (object["workspaceId"] as? String) ?? key
        guard isValidIdentifier(workspaceID) else { continue }
        hints[workspaceID] = ParadevAppState.AgentHint(
          agent: cleanAgent(object["agent"] as? String ?? object["agentId"] as? String),
          agentSessionID: cleanSessionID(object["sessionId"] as? String ?? object["agentSessionId"] as? String),
          status: cleanText(object["status"] as? String, limit: 32)?.lowercased()
        )
      }
    }
    return ParadevAppState(
      workspaceHints: hints,
      lastRunVersion: cleanText(root["lastRunVersion"] as? String, limit: 48)
    )
  }

  /// Maps Paradev workspace/task state into Tamok's `SessionState`.
  public static func mapState(_ workspace: ParadevWorkspace, hintStatus: String? = nil) -> SessionState {
    let raw = (hintStatus ?? workspace.taskStatusType ?? workspace.taskStatus ?? "").lowercased()
    switch raw {
    case "permission", "needs_permission", "waiting_permission":
      return .needsYou(reason: .permission)
    case "question", "needs_input", "waiting_input", "blocked":
      return .needsYou(reason: .question)
    case "working", "running", "in_progress", "started", "active":
      return .working
    case "error", "failed", "canceled", "cancelled":
      return .failed
    case "done", "completed", "ready":
      return .done
    default:
      return workspace.isUnread ? .done : .idle
    }
  }

  static func parseTimestamp(_ raw: String) -> Date? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let numeric = Double(trimmed), numeric.isFinite, numeric > 0 {
      // Drizzle stores JS `Date.now()` milliseconds (>= 1e11) or Unix seconds.
      let seconds = numeric >= 100_000_000_000 ? numeric / 1000.0 : numeric
      return Date(timeIntervalSince1970: seconds)
    }
    return ISODate.parse(trimmed)
  }

  static func cleanPath(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw.utf8.count <= 4096, !raw.utf8.contains(0), raw.hasPrefix("/") else {
      return nil
    }
    return raw
  }

  static func cleanText(_ raw: String?, limit: Int = WireLimits.maxPreviewCharacters) -> String? {
    guard let raw else { return nil }
    let oneLine = raw.oneLine(limit: limit)
    return oneLine.isEmpty ? nil : oneLine
  }

  private static func cleanAgent(_ raw: String?) -> String? {
    guard let value = cleanText(raw, limit: 32)?.lowercased() else { return nil }
    switch value {
    case "claude", "claude-code", "claudecode": return "claude"
    case "codex", "openai-codex": return "codex"
    case "gemini", "gemini-cli": return "gemini"
    case "opencode": return "opencode"
    default: return value
    }
  }

  private static func cleanSessionID(_ raw: String?) -> String? {
    guard let raw = cleanText(raw, limit: 128), !raw.contains("/"), !raw.contains("..") else { return nil }
    return raw
  }
}
