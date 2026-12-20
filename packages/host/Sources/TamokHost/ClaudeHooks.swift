import Foundation
import TamokProtocol

/// Errors from parsing Claude Code hook bodies. Bodies are untrusted input: size-capped, never logged.
public enum HookParseError: Error, Equatable, Sendable {
  case tooLarge
  case malformed
  case wrongEvent
}

/// Errors when a client's decision does not fit the held prompt.
public enum HookAnswerError: Error, Equatable, Sendable {
  /// `AskUserQuestion` needs an answer; a bare allow would be ignored by Claude Code.
  case needsAnswer
  /// `.answer` sent for a tool-use prompt.
  case notAQuestion
}

/// Field caps for hook payloads (docs/CLAUDE.md, non-negotiable 3).
enum HookLimits {
  static let maxBodyBytes = 2 * 1024 * 1024
  static let maxIDCharacters = 256
  static let maxToolNameCharacters = 128
  static let maxChoices = 10
}

/// The body of a Claude Code `PermissionRequest` hook, as documented in
/// https://code.claude.com/docs/en/hooks#permissionrequest-input (verified 2026-11-27,
/// Verified against Claude Code 2.x hook payloads. Only the fields Tamok uses are kept.
public struct ClaudePermissionHook: Equatable, Sendable {
  public let sessionID: String
  public let cwd: String?
  public let toolName: String
  let toolNameComplete: Bool
  public let toolInput: JSONValue
  public let permissionMode: String?

  public init(sessionID: String, cwd: String?, toolName: String, toolInput: JSONValue, permissionMode: String? = nil) {
    self.sessionID = sessionID
    self.cwd = cwd
    self.toolName = String(toolName.prefix(HookLimits.maxToolNameCharacters))
    toolNameComplete = self.toolName == toolName
    self.toolInput = toolInput
    self.permissionMode = permissionMode
  }

  /// Parses a hook body. Pure; throws instead of guessing.
  public static func parse(_ data: Data) throws -> ClaudePermissionHook {
    guard data.count <= HookLimits.maxBodyBytes else { throw HookParseError.tooLarge }
    guard String(data: data, encoding: .utf8) != nil, let raw = try? JSONDecoder().decode(
      RawPermissionHook.self,
      from: data
    )
    else { throw HookParseError.malformed }
    if let event = raw.hookEventName, event != "PermissionRequest" {
      throw HookParseError.wrongEvent
    }
    guard !raw.sessionID.isEmpty, raw.sessionID.count <= HookLimits.maxIDCharacters,
          !raw.toolName.isEmpty, let toolInput = raw.toolInput else { throw HookParseError.malformed }
    return ClaudePermissionHook(
      sessionID: raw.sessionID,
      cwd: raw.cwd.map { String($0.prefix(4096)) },
      toolName: raw.toolName,
      toolInput: toolInput,
      permissionMode: raw.permissionMode.map { String($0.prefix(64)) }
    )
  }

  /// The hook response body for a decision, per
  /// https://code.claude.com/docs/en/hooks#permissionrequest-decision-control.
  public func responseBody(for decision: PermissionDecision, agent: AgentKind = .claude) throws -> Data {
    var decisionObject: [String: JSONValue]
    switch decision {
    case .allow:
      if agent == .claude, toolName == "AskUserQuestion" {
        throw HookAnswerError.needsAnswer
      }
      decisionObject = ["behavior": .string("allow")]
      if agent == .claude, toolName == "ExitPlanMode" {
        // Plan approval is ignored without `updatedInput` (docs: "AskUserQuestion and ExitPlanMode need this field").
        decisionObject["updatedInput"] = toolInput
      }
    case let .deny(message):
      decisionObject = [
        "behavior": .string("deny"),
        "message": .string(WireLimits.truncate(message ?? "The user denied this from Tamok.", to: 2000)),
      ]
    case let .answer(text), let .customAnswer(text):
      guard agent == .claude, let question = singleQuestion else { throw HookAnswerError.notAQuestion }
      guard text.utf8.count <= WireLimits.maxComposerCharacters else {
        throw WireError(code: .refused, message: "Answer exceeds the message length limit.")
      }
      var updated: [String: JSONValue] = if case let .object(object) = toolInput {
        object
      } else {
        [:]
      }
      updated["answers"] = .object([
        question.text: .string(text),
      ])
      decisionObject = ["behavior": .string("allow"), "updatedInput": .object(updated)]
    }
    let body: JSONValue = .object([
      "hookSpecificOutput": .object([
        "hookEventName": .string("PermissionRequest"),
        "decision": .object(decisionObject),
      ]),
    ])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
  }
}

/// Any other Claude Code hook event, reduced to the status signal it carries.
public struct ClaudeHookEvent: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case notification(type: String?)
    case stop
    case stopFailure
    case postToolUse
    /// Before a tool runs: carries the row's activity line (TAM-16). Not a permission prompt.
    case preToolUse
    case permissionDenied
    case sessionStart
    case sessionEnd
    case userPromptSubmit
    /// A batch of the assistant's reply while it streams (TAM-44). Display-only in Claude Code: the host
    /// never answers with `displayContent`, so the text on the Mac stays as it is.
    case messageDisplay(MessageDisplayBatch)
    /// A subagent (Claude Code's Agent tool) began or ended inside this session. `agentID` names it.
    case subagentStart
    case subagentStop
    case other(String)
  }

  /// Which held permission prompts an event resolves (the user answered at the Mac).
  public enum Clears: Equatable, Sendable {
    case none
    case tool(String)
    case all
  }

  public let sessionID: String
  public let cwd: String?
  private(set) var root = true
  /// The subagent this event comes from or is about (`agent_id`); nil for the main agent, and when the id is empty
  /// or longer than `WireLimits.maxSubagentIDCharacters`.
  public private(set) var agentID: String?
  /// The ids of the subagents a main-agent `Stop` lists as still running in the background (`background_tasks`),
  /// at most `ActiveSubagents.maxPerSession`; nil when the payload has no such list (older Claude Code, Codex).
  public private(set) var runningBackgroundSubagents: [String]?
  public let kind: Kind
  public private(set) var sessionStartModel: String?
  public let toolName: String?
  /// The tool's one-line summary for `PreToolUse` (command, path, pattern…), capped; nil otherwise.
  public let toolSummary: String?

  public init(sessionID: String, cwd: String?, kind: Kind, toolName: String? = nil, toolSummary: String? = nil) {
    self.sessionID = sessionID
    self.cwd = cwd
    self.kind = kind
    self.toolName = toolName
    self.toolSummary = toolSummary
  }

  public static func parse(_ data: Data) throws -> ClaudeHookEvent {
    guard data.count <= HookLimits.maxBodyBytes else { throw HookParseError.tooLarge }
    guard let raw = try? JSONDecoder().decode(RawHookEvent.self, from: data), !raw.sessionID.isEmpty else {
      throw HookParseError.malformed
    }
    let kind: Kind = if raw.hookEventName == "Notification" {
      .notification(type: raw.notificationType.map { String($0.prefix(64)) })
    } else if raw.hookEventName == "MessageDisplay" {
      .messageDisplay(MessageDisplayBatch(
        messageID: String((raw.messageID ?? "").prefix(HookLimits.maxIDCharacters)),
        index: max(0, raw.index ?? 0),
        final: raw.final ?? false,
        delta: String((raw.delta ?? "").suffix(StreamingText.maxCharacters))
      ))
    } else {
      eventKinds[raw.hookEventName] ?? .other(String(raw.hookEventName.prefix(64)))
    }
    var event = ClaudeHookEvent(
      sessionID: String(raw.sessionID.prefix(HookLimits.maxIDCharacters)),
      cwd: raw.cwd.map { String($0.prefix(4096)) },
      kind: kind,
      toolName: raw.toolName.map { String($0.prefix(HookLimits.maxToolNameCharacters)) },
      toolSummary: kind == .preToolUse ? raw.toolInput.map(Self.summary) : nil
    )
    event.root = raw.agentID == nil && raw.parentSessionID == nil && raw.parentThreadID == nil
    event.agentID = raw.agentID.flatMap(Self.subagentID)
    if kind == .stop, event.root {
      event.runningBackgroundSubagents = raw.backgroundTasks.map(Self.runningSubagents)
    }
    if kind == .sessionStart, case let .string(name) = raw.model, ModelChange.validName(name) {
      event.sessionStartModel = name
    }
    return event
  }

  static func subagentID(_ value: String) -> String? {
    value.isEmpty || value.count > WireLimits.maxSubagentIDCharacters ? nil : value
  }

  /// Running subagents among `background_tasks` entries (`{"id", "type": "subagent", "status": "running"}`);
  /// background shells and finished runs are skipped.
  static func runningSubagents(_ tasks: JSONValue) -> [String] {
    guard case let .array(entries) = tasks else { return [] }
    var ids: [String] = []
    for entry in entries where ids.count < ActiveSubagents.maxPerSession {
      guard entry["type"]?.stringValue == "subagent", entry["status"]?.stringValue == "running",
            let id = entry["id"]?.stringValue.flatMap(subagentID), !ids.contains(id) else { continue }
      ids.append(id)
    }
    return ids
  }

  /// The command, path, pattern or URL of a tool input: its first line, capped. Never the whole payload.
  static func summary(_ input: JSONValue) -> String {
    let keys = [
      "command",
      "cmd",
      "file_path",
      "path",
      "notebook_path",
      "pattern",
      "url",
      "query",
      "description",
      "skill",
    ]
    for key in keys {
      if let value = input[key]?.stringValue, !value.isEmpty {
        let first = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
        return String(first.prefix(WireLimits.maxActivityCharacters * 2))
      }
    }
    return ""
  }

  /// The session state this event implies, or nil when it says nothing about state.
  public var state: SessionState? {
    switch kind {
    case let .notification(type):
      switch type {
      case "permission_prompt": .needsYou(reason: .permission)
      case "elicitation_dialog", "elicitation_url_dialog": .needsYou(reason: .question)
      case "idle_prompt": .idle
      default: nil
      }
    case .stop, .sessionStart: .idle
    case .stopFailure: .failed
    case .postToolUse, .preToolUse, .permissionDenied, .userPromptSubmit, .messageDisplay: .working
    case .sessionEnd: .done
    case .subagentStart, .subagentStop, .other: nil
    }
  }

  public var clears: Clears {
    switch kind {
    case .postToolUse, .permissionDenied: toolName.map(Clears.tool) ?? .none
    case .stop, .stopFailure, .sessionEnd, .userPromptSubmit: .all
    case .notification, .sessionStart, .preToolUse, .messageDisplay, .subagentStart, .subagentStop, .other: .none
    }
  }

  /// What this event does to the row's activity line: a tool line before a tool runs, cleared at turn
  /// boundaries, otherwise kept (PostToolUse keeps the last tool while the agent thinks).
  public var activity: HookActivity {
    switch kind {
    case .preToolUse: .set(ActivityLine.tool(name: toolName ?? "tool", summary: toolSummary ?? ""))
    case .stop, .stopFailure, .sessionEnd, .userPromptSubmit, .sessionStart: .clear
    case .notification, .postToolUse, .permissionDenied, .messageDisplay, .subagentStart, .subagentStop, .other: .keep
    }
  }
}

private let eventKinds: [String: ClaudeHookEvent.Kind] = [
  "Stop": .stop,
  "StopFailure": .stopFailure,
  "PostToolUse": .postToolUse,
  "PreToolUse": .preToolUse,
  "PermissionDenied": .permissionDenied,
  "SessionStart": .sessionStart,
  "SessionEnd": .sessionEnd,
  "UserPromptSubmit": .userPromptSubmit,
  "SubagentStart": .subagentStart,
  "SubagentStop": .subagentStop,
]

private struct RawPermissionHook: Decodable {
  let sessionID: String
  let cwd: String?
  let hookEventName: String?
  let toolName: String
  let toolInput: JSONValue?
  let permissionMode: String?

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    sessionID = try fields.decode(String.self, forKey: .sessionID)
    cwd = try fields.decodeIfPresent(String.self, forKey: .cwd)
    hookEventName = try fields.decodeIfPresent(String.self, forKey: .hookEventName)
    toolName = try fields.decode(String.self, forKey: .toolName)
    // Null is an explicit tool argument. A missing field supplies no evidence.
    toolInput = fields.contains(.toolInput) ? try fields.decode(JSONValue.self, forKey: .toolInput) : nil
    permissionMode = try fields.decodeIfPresent(String.self, forKey: .permissionMode)
  }

  enum CodingKeys: String, CodingKey {
    case sessionID = "session_id"
    case cwd
    case hookEventName = "hook_event_name"
    case toolName = "tool_name"
    case toolInput = "tool_input"
    case permissionMode = "permission_mode"
  }
}

private struct RawHookEvent: Decodable {
  let agentID: String?
  let parentSessionID: String?
  let parentThreadID: String?
  let sessionID: String
  let cwd: String?
  let hookEventName: String
  let model: JSONValue?
  let toolName: String?
  let notificationType: String?
  let toolInput: JSONValue?
  /// `Stop` and `SubagentStop`: the session's background tasks (Claude Code 2.1.353 and later).
  let backgroundTasks: JSONValue?
  // MessageDisplay (TAM-44).
  let messageID: String?
  let index: Int?
  let final: Bool?
  let delta: String?

  enum CodingKeys: String, CodingKey {
    case agentID = "agent_id"
    case parentSessionID = "parent_session_id"
    case parentThreadID = "parent_thread_id"
    case sessionID = "session_id"
    case cwd
    case hookEventName = "hook_event_name"
    case model
    case toolName = "tool_name"
    case notificationType = "notification_type"
    case toolInput = "tool_input"
    case backgroundTasks = "background_tasks"
    case messageID = "message_id"
    case index
    case final
    case delta
  }
}

/// One `MessageDisplay` call: the newly completed lines of an assistant message (the last batch may end
/// mid-line), its position in the message, and whether it is the last
/// (docs/versions/2026-11-28-claude-message-display-hook.md). `delta` is capped at
/// `StreamingText.maxCharacters`, keeping its end.
public struct MessageDisplayBatch: Equatable, Sendable {
  public var messageID: String
  public var index: Int
  public var final: Bool
  public var delta: String

  public init(messageID: String, index: Int, final: Bool, delta: String) {
    self.messageID = messageID
    self.index = index
    self.final = final
    self.delta = delta
  }
}
