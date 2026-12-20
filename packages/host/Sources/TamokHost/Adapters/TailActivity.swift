import Foundation
import TamokProtocol

/// What a transcript tail says about a session for its inbox row (TAM-39, TAM-16).
public struct TailActivity: Equatable, Sendable {
  /// The `timestamp` of the last real message. Never the file's mtime.
  public var lastActivityAt: Date?
  /// The last tool call ("$ pnpm test") or the first line of the last assistant text; nil when the newest
  /// message is the user's (the agent has not answered yet).
  public var activityLine: String?

  public init(lastActivityAt: Date? = nil, activityLine: String? = nil) {
    self.lastActivityAt = lastActivityAt
    self.activityLine = activityLine
  }
}

extension ClaudeParsers {
  /// Last activity: the `timestamp` of the last `user`/`assistant` line without `isMeta`. Everything else
  /// is skipped: metadata lines Claude Code appends while idle (`permission-mode`, `session-owner`,
  /// `ai-title`, …), `system` lines (`away_summary`, `turn_duration`, `stop_hook_summary`; they inflated
  /// Njunis's hours, docs/versions/2026-11-28-njunis-api-v1.md), attachments and queue operations.
  /// Tool results are `user` lines and count: the agent is working.
  ///
  /// Activity line: from the newest message line that yields a visible entry (`transcriptEntries`): a tool
  /// call as `ActivityLine.tool`, assistant text as its first line, a user prompt as nil.
  /// `includeSidechain` reads a subagent's own file (TAM-47), where every line is a sidechain line.
  public static func tailActivity(_ data: Data, includeSidechain: Bool = false) -> TailActivity {
    var activity = TailActivity()
    var lineDone = false
    let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
    for line in lines.reversed() {
      guard line.count <= 2 * 1024 * 1024,
            line.firstRange(of: TailMarker.user) != nil || line.firstRange(of: TailMarker.assistant) != nil,
            let object = JSONLines.object(Data(line)),
            let type = object["type"] as? String, type == "user" || type == "assistant",
            object["isMeta"] as? Bool != true, includeSidechain || object["isSidechain"] as? Bool != true
      else { continue }
      if type == "user", line.firstRange(of: notificationMarker) != nil,
         notificationText(object)?.hasPrefix("<task-notification>") == true
      {
        continue
      }
      if activity.lastActivityAt == nil {
        activity.lastActivityAt = ISODate.parse(object["timestamp"])
      }
      if !lineDone, let entry = transcriptEntries(object, includeSidechain: includeSidechain).last {
        activity.activityLine = ActivityLine.from(entry)
        lineDone = true
      }
      if activity.lastActivityAt != nil, lineDone {
        break
      }
    }
    return activity
  }

  private enum TailMarker {
    static let user = Data("\"type\":\"user\"".utf8)
    static let assistant = Data("\"type\":\"assistant\"".utf8)
  }
}

public extension CodexParsers {
  /// Last activity: the last line with a `timestamp` (Codex writes no idle metadata). Activity line: the
  /// newest tool call or assistant message.
  static func tailActivity(_ data: Data) -> TailActivity {
    var activity = TailActivity()
    for line in JSONLines.objects(data).reversed() {
      if let date = ISODate.parse(line["timestamp"]) {
        activity.lastActivityAt = date
        break
      }
    }
    if let entry = transcript(data, limit: 1).last {
      activity.activityLine = ActivityLine.from(entry)
    }
    return activity
  }
}

/// One row line, capped at `WireLimits.maxActivityCharacters`. Built from tool names and their one-line
/// summaries; never from tool output.
public enum ActivityLine {
  static let shellTools: Set<String> = [
    "Bash", "PowerShell", "shell", "exec_command", "local_shell", "local_shell_call", "run_command",
  ]
  static let editTools: Set<String> = [
    "Edit", "MultiEdit", "Write", "NotebookEdit", "apply_patch", "edit_file", "write_file",
  ]

  /// A tool call: "$ pnpm test", "Reading Parser.swift", "Editing c.ts", "linear · save_issue".
  public static func tool(name: String, summary: String) -> String {
    let summary = firstLineOf(summary)
    let text: String = if shellTools.contains(name) {
      summary.isEmpty ? "Running a command" : "$ " + summary
    } else if editTools.contains(name) {
      summary.isEmpty ? "Editing" : "Editing " + basename(summary)
    } else {
      describe(name: name, summary: summary)
    }
    return cap(text)
  }

  private static func describe(name: String, summary: String) -> String {
    func with(_ prefix: String) -> String {
      summary.isEmpty ? name : prefix + summary
    }
    switch name {
    case "Read", "read_file": return summary.isEmpty ? "Reading" : "Reading " + basename(summary)
    case "Grep", "Glob": return with("Searching ")
    case "WebFetch", "WebSearch", "search_web": return with("Web · ")
    case "Task", "Agent", "invoke_subagent": return with("Subagent · ")
    case "Skill": return summary.isEmpty ? name : "/" + summary
    default:
      let parts = name.components(separatedBy: "__")
      if parts.count >= 3, parts[0] == "mcp" {
        let server = parts[1]
        let tool = parts[2...].joined(separator: "__")
        return summary.isEmpty ? "\(server) · \(tool)" : "\(server) · \(tool) · \(summary)"
      }
      return summary.isEmpty ? name : "\(name) · \(summary)"
    }
  }

  /// The first non-empty line of assistant text, with Markdown links reduced to their text and emphasis,
  /// code and heading marks removed.
  public static func firstLine(ofText text: String) -> String? {
    for raw in text.split(whereSeparator: \.isNewline) {
      var line = String(raw.prefix(2000))
      line = line.replacing(/\[([^\]]+)\]\([^)]*\)/) { String($0.1) }
      line = line.replacing(/[*_`#>]+/, with: "")
      line = line.trimmingCharacters(in: .whitespaces)
      if !line.isEmpty {
        return cap(line)
      }
    }
    return nil
  }

  /// The row line for a transcript entry: tools and assistant text; nil for user and system entries.
  static func from(_ entry: TranscriptEntry) -> String? {
    switch entry.role {
    case .tool: tool(name: entry.toolName ?? "tool", summary: entry.text)
    case .assistant: firstLine(ofText: entry.text)
    case .user, .system: nil
    }
  }

  static func cap(_ text: String) -> String {
    text.oneLine(limit: WireLimits.maxActivityCharacters)
  }

  private static func firstLineOf(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    return line.trimmingCharacters(in: .whitespaces)
  }

  private static func basename(_ path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? path
  }
}
