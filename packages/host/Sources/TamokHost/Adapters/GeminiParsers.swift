import Foundation
import TamokProtocol

/// Pure parsers for Google Antigravity (`agy`) CLI commands, cache metadata and turn state
/// (verified on agy 1.5.26, docs/versions/2026-12-08-antigravity-agy-sessions.md).
/// Untrusted input: every text is capped, nothing is executed.
public enum GeminiParsers {
  public struct CommandFlags: Equatable, Sendable {
    public var isInteractive: Bool
    public var resumedConversationID: String?
    public var model: String?
    public var effort: String?
  }

  public struct ConversationMeta: Equatable, Sendable {
    public var id: String
    public var title: String?
    public var preview: String?
    public var updatedAt: Date?
    public var workspacePaths: [String]
    public var isInternal: Bool
  }

  public struct TurnStatus: Equatable, Sendable {
    public var state: SessionState = .unknown
    public var lastEventAt: Date?
  }

  static let nonInteractiveSubcommands: Set<String> = [
    "acp", "agent", "agents", "changelog", "conversations", "help", "install",
    "mcp", "mic-serve", "models", "plugin", "plugins", "remote-control", "update", "usage",
  ]

  static let nonInteractiveFlags: Set<String> = [
    "-p", "--print", "--prompt", "-h", "--help", "-v", "--version",
  ]

  static let valueFlags: Set<String> = [
    "--add-dir", "--agent", "--conversation", "-r", "--resume", "--effort",
    "--input-format", "--json-schema", "--log-file", "--mode", "--model",
    "--output-format", "--print-timeout", "--project", "--settings",
  ]

  static let effortSuffixes: Set<String> = ["low", "medium", "high", "xhigh", "max"]

  /// Whether `command` is an interactive `agy` TUI invocation (excluding one-shot print mode and subcommands).
  public static func isInteractive(_ command: String) -> Bool {
    commandFlags(command).isInteractive
  }

  /// Parses `agy` command flags up to `-i`/`--prompt-interactive`, where flattened `ps` prompts begin.
  public static func commandFlags(_ command: String) -> CommandFlags {
    let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init)
    guard let first = tokens.first, (first as NSString).lastPathComponent == "agy" else {
      return CommandFlags(isInteractive: false)
    }
    var resumedID: String?
    var model: String?
    var effort: String?
    var index = 1
    while index < tokens.count {
      let token = tokens[index]
      if isInteractivePromptFlag(token) {
        return CommandFlags(isInteractive: true, resumedConversationID: resumedID, model: model, effort: effort)
      }
      if isNonInteractiveFlag(token) {
        return CommandFlags(isInteractive: false)
      }
      if let (flag, value) = splitInlineFlag(token) {
        recordFlag(flag, value: value, resumedID: &resumedID, model: &model, effort: &effort)
        index += 1
        continue
      }
      if valueFlags.contains(token) {
        if index + 1 < tokens.count {
          recordFlag(token, value: tokens[index + 1], resumedID: &resumedID, model: &model, effort: &effort)
        }
        index += 2
        continue
      }
      if !token.hasPrefix("-"), nonInteractiveSubcommands.contains(token) {
        return CommandFlags(isInteractive: false)
      }
      index += 1
    }
    return CommandFlags(isInteractive: true, resumedConversationID: resumedID, model: model, effort: effort)
  }

  private static func isInteractivePromptFlag(_ token: String) -> Bool {
    token == "-i" || token == "--prompt-interactive"
      || token.hasPrefix("--prompt-interactive=") || token.hasPrefix("-i=")
  }

  private static func isNonInteractiveFlag(_ token: String) -> Bool {
    nonInteractiveFlags.contains(token) || token.hasPrefix("--print=")
      || token.hasPrefix("--prompt=") || token.hasPrefix("-p=")
  }

  private static func splitInlineFlag(_ token: String) -> (String, String)? {
    guard token.hasPrefix("-"), let equals = token.firstIndex(of: "=") else { return nil }
    let flag = String(token[..<equals])
    guard valueFlags.contains(flag) else { return nil }
    return (flag, String(token[token.index(after: equals)...]))
  }

  private static func recordFlag(
    _ flag: String,
    value: String,
    resumedID: inout String?,
    model: inout String?,
    effort: inout String?
  ) {
    switch flag {
    case "-r", "--resume", "--conversation":
      if let uuid = UUID(uuidString: value) {
        resumedID = uuid.uuidString.lowercased()
      }
    case "--model":
      if ModelChange.validName(value) {
        model = value
      }
    case "--effort":
      if ModelChange.validName(value) {
        effort = value
      }
    default:
      break
    }
  }

  /// Parses `cache/conversation_metadata.json` (`{"conversations": {"<uuid>": {...}}}`).
  public static func metadata(_ data: Data) -> [String: ConversationMeta] {
    guard let root = JSONLines.object(data),
          let conversations = root["conversations"] as? [String: Any]
    else { return [:] }
    var result: [String: ConversationMeta] = [:]
    for (key, value) in conversations {
      guard let uuid = UUID(uuidString: key),
            let entry = value as? [String: Any],
            let summary = entry["summary"] as? [String: Any]
      else { continue }
      let id = uuid.uuidString.lowercased()
      let uris = summary["WorkspaceURIs"] as? [String] ?? []
      let isInternal = (entry["is_internal"] as? Bool ?? false) || (summary["Internal"] as? Bool ?? false)
      result[id] = ConversationMeta(
        id: id,
        title: cappedLine(summary["Title"]),
        preview: cappedLine(summary["Preview"]),
        updatedAt: parseDate(entry["last_modified_time"]) ?? parseDate(summary["UpdatedAt"]),
        workspacePaths: uris.compactMap(workspacePath(from:)),
        isInternal: isInternal
      )
    }
    return result
  }

  private static func cappedLine(_ value: Any?) -> String? {
    guard let text = value as? String else { return nil }
    let clean = text.oneLine(limit: WireLimits.maxPreviewCharacters)
    return clean.isEmpty ? nil : clean
  }

  /// Parses `cache/last_conversations.json` (`{"/path/to/repo": "<uuid>"}`).
  public static func lastConversations(_ data: Data) -> [String: String] {
    guard let root = JSONLines.object(data) else { return [:] }
    var result: [String: String] = [:]
    for (path, value) in root {
      guard let rawID = value as? String, let uuid = UUID(uuidString: rawID), path.hasPrefix("/") else { continue }
      result[normalizePath(path)] = uuid.uuidString.lowercased()
    }
    return result
  }
}

public extension GeminiParsers {
  /// Live turn state from a bounded tail of `transcript.jsonl`.
  static func turnStatus(_ data: Data) -> TurnStatus {
    var status = TurnStatus()
    for line in JSONLines.objects(data) {
      applyStatusLine(line, to: &status)
    }
    return status
  }

  private static func applyStatusLine(_ line: [String: Any], to status: inout TurnStatus) {
    let stepStatus = (line["status"] as? String)?.uppercased()
    let created = parseDate(line["created_at"])
    switch line["type"] as? String {
    case "USER_INPUT":
      status.state = .working
      status.lastEventAt = created ?? status.lastEventAt
    case "PLANNER_RESPONSE":
      status.state = plannerState(line: line, stepStatus: stepStatus)
      status.lastEventAt = created ?? status.lastEventAt
    case "GENERIC":
      status.state = genericState(stepStatus: stepStatus)
      status.lastEventAt = created ?? status.lastEventAt
    case "SYSTEM_MESSAGE":
      status.lastEventAt = status.lastEventAt ?? created
    default:
      break
    }
  }

  private static func genericState(stepStatus: String?) -> SessionState {
    switch stepStatus {
    case "WAITING", "WAITING_FOR_USER": .needsYou(reason: .permission)
    case "CANCELLED", "CANCELED": .idle
    default: .working
    }
  }

  private static func plannerState(line: [String: Any], stepStatus: String?) -> SessionState {
    switch stepStatus {
    case "ERROR", "FAILED": return .failed
    case "RUNNING", "PENDING": return .working
    case "WAITING", "WAITING_FOR_USER": return .needsYou(reason: .input)
    case "CANCELLED", "CANCELED": return .idle
    default: break
    }
    let calls = line["tool_calls"] as? [[String: Any]] ?? []
    if calls.contains(where: { $0["name"] as? String == "ask_question" }) {
      return .needsYou(reason: .question)
    }
    return calls.isEmpty ? .idle : .working
  }

  /// Last observed model and effort from `PLANNER_RESPONSE` entries, with optional CLI launch fallback.
  static func sessionModel(
    _ data: Data,
    fallbackModel: String? = nil,
    fallbackEffort: String? = nil
  ) -> SessionModel? {
    for line in JSONLines.objects(data).reversed() {
      guard line["type"] as? String == "PLANNER_RESPONSE",
            let rawModel = line["model"] as? String,
            ModelChange.validName(rawModel)
      else { continue }
      let split = splitModelSlug(rawModel)
      return SessionModel(
        name: split.name,
        effort: split.effort ?? fallbackEffort.flatMap { ModelChange.validName($0) ? $0 : nil },
        observedAt: parseDate(line["created_at"])
      )
    }
    guard let fallbackModel, ModelChange.validName(fallbackModel) else { return nil }
    let split = splitModelSlug(fallbackModel)
    let effort = fallbackEffort.flatMap { ModelChange.validName($0) ? $0 : nil } ?? split.effort
    return SessionModel(name: split.name, effort: effort, observedAt: nil)
  }

  /// Splits `gemini-4-neon-xhigh` → `("gemini-4-neon", "xhigh")`; leaves unsuffixed slugs intact.
  static func splitModelSlug(_ slug: String) -> (name: String, effort: String?) {
    guard let dash = slug.lastIndex(of: "-"), dash > slug.startIndex else {
      return (slug, nil)
    }
    let suffix = String(slug[slug.index(after: dash)...])
    guard effortSuffixes.contains(suffix) else { return (slug, nil) }
    let base = String(slug[..<dash])
    guard ModelChange.validName(base) else { return (slug, nil) }
    return (base, suffix)
  }

  /// Last activity timestamp and inbox activity line from a bounded transcript tail.
  static func tailActivity(_ data: Data) -> TailActivity {
    var activity = TailActivity()
    for line in JSONLines.objects(data).reversed() {
      guard let type = line["type"] as? String,
            type == "USER_INPUT" || type == "PLANNER_RESPONSE" || type == "GENERIC"
      else { continue }
      if let date = parseDate(line["created_at"]) {
        activity.lastActivityAt = date
        break
      }
    }
    if let entry = transcript(data, limit: 1).last {
      activity.activityLine = ActivityLine.from(entry)
    }
    return activity
  }

  internal static func workspacePath(from uri: String) -> String? {
    if uri.hasPrefix("/") {
      return normalizePath(uri)
    }
    guard let url = URL(string: uri), url.isFileURL else { return nil }
    let path = url.path(percentEncoded: false)
    guard path.hasPrefix("/") else { return nil }
    return normalizePath(path)
  }

  internal static func normalizePath(_ path: String) -> String {
    var trimmed = path
    while trimmed.count > 1, trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    return trimmed
  }

  /// Parses RFC 3339 timestamps including nanosecond precision (`2026-12-08T10:21:06.127093564+02:00`).
  internal static func parseDate(_ value: Any?) -> Date? {
    if let date = ISODate.parse(value) {
      return date
    }
    guard let text = value as? String, let dot = text.firstIndex(of: ".") else { return nil }
    let afterDot = text.index(after: dot)
    let endFraction = text[afterDot...].firstIndex(where: { !$0.isNumber }) ?? text.endIndex
    let fraction = text[afterDot ..< endFraction]
    guard fraction.count > 3 else { return nil }
    let shortened = String(text[..<afterDot]) + String(fraction.prefix(3)) + String(text[endFraction...])
    return ISODate.parse(shortened)
  }
}
