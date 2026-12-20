import Foundation
import TamokProtocol

/// The demo parent's subagents (TAM-47): the working Codex session "Refactor the config parser" runs two
/// helpers, one recent failure and older finished history. Fictional content only.
nonisolated extension DemoScript {
  static let subagentParent = "demo-parser"

  /// The working parent includes old finished helpers; the notes session has only finished history.
  static func withSubagents(_ session: SessionSummary, now: Date) -> SessionSummary {
    switch session.id {
    case subagentParent: session.withSubagents(subagents(now: now))
    case "demo-notes": session.withSubagents(finishedSubagents(count: 12, now: now))
    default: session
    }
  }

  static func subagents(now: Date) -> [SubagentSummary] {
    [
      SubagentSummary(
        id: "019d5a10-0000-7000-8000-000000000001",
        title: "Boole · parser_tests",
        status: .running,
        activityLine: "$ swift test --filter ConfigParserTests",
        startedAt: now.addingTimeInterval(-420),
        lastActivityAt: now.addingTimeInterval(-3)
      ),
      SubagentSummary(
        id: "019d5a10-0000-7000-8000-000000000002",
        title: "Popper · find_callers",
        status: .running,
        activityLine: "Searching Sources for ConfigParser(",
        startedAt: now.addingTimeInterval(-300),
        lastActivityAt: now.addingTimeInterval(-11)
      ),
      SubagentSummary(
        id: "019d5a10-0000-7000-8000-000000000003",
        title: "Hume · benchmark_old_parser",
        status: .failed,
        startedAt: now.addingTimeInterval(-900),
        lastActivityAt: now.addingTimeInterval(-640)
      ),
    ] + finishedSubagents(count: 9, now: now, includingOldFailure: true)
  }

  private static func finishedSubagents(count: Int, now: Date, includingOldFailure: Bool = false) -> [SubagentSummary] {
    (1 ... count).map { index in
      SubagentSummary(
        id: "demo-finished-\(index)", title: "Finished check \(index)",
        status: includingOldFailure && index == 1 ? .failed : .done,
        startedAt: now.addingTimeInterval(-8 * 3600),
        lastActivityAt: now.addingTimeInterval(-6 * 3600 - Double(index * 60))
      )
    }
  }

  static func subagentTranscript(_ subagentId: String, now: Date) -> [TranscriptEntry]? {
    let ids = subagents(now: now).map(\.id)
    func entry(_ index: Int, _ role: TranscriptEntry.Role, _ text: String, tool: String? = nil) -> TranscriptEntry {
      TranscriptEntry(
        id: "\(subagentId)-\(index)", role: role, text: text, toolName: tool,
        timestamp: now.addingTimeInterval(Double(index * 15 - 400))
      )
    }
    if let index = Int(subagentId.replacingOccurrences(of: "demo-finished-", with: "")),
       (1 ... 12).contains(index), subagentId == "demo-finished-\(index)"
    {
      return [entry(0, .user, "Run demo check \(index)."), entry(1, .assistant, "Finished demo check \(index).")]
    }
    switch subagentId {
    case ids[0]:
      return [
        entry(0, .user, "Write tests for the new ConfigParser: empty files, comments and duplicate keys."),
        entry(1, .assistant, "I'll add the three cases to ConfigParserTests and run them."),
        entry(2, .tool, "Tests/ConfigParserTests.swift", tool: "apply_patch"),
        entry(3, .tool, "swift test --filter ConfigParserTests", tool: "exec_command"),
      ]
    case ids[1]:
      return [
        entry(0, .user, "List every caller of ConfigParser( outside Sources/Config."),
        entry(1, .tool, "rg -n \"ConfigParser(\" Sources", tool: "exec_command"),
        entry(2, .assistant, "Four callers so far: App.swift, CLI.swift and two in the importer."),
      ]
    case ids[2]:
      return [
        entry(0, .user, "Benchmark the old parser against the new one on fixtures/large.toml."),
        entry(1, .tool, "swift run -c release parser-bench fixtures/large.toml", tool: "exec_command"),
        entry(2, .assistant, "The benchmark target does not build on this branch: parser-bench was removed."),
      ]
    default:
      return nil
    }
  }
}

/// The demo host's answer to `readSubagent`: the transcript, then the result.
extension DemoHost {
  func handleReadSubagent(requestId: String, sessionId: String, subagentId: String) async {
    guard sessions[sessionId]?.subagents?.contains(where: { $0.id == subagentId }) == true,
          let entries = DemoScript.subagentTranscript(subagentId, now: Date())
    else {
      let error = WireError(code: .unknownSession, message: "No such subagent in this session")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    await emit(.subagentTranscript(SubagentTranscript(sessionId: sessionId, subagentId: subagentId, entries: entries)))
    await emit(.writeResult(requestId: requestId, error: nil))
  }
}
