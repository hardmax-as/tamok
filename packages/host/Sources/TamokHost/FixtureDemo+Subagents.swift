import Foundation
import TamokProtocol

/// The demo parent's three subagents (TAM-47): the "auth" session runs one review, finished a docs check and
/// has one that failed. Content is invented.
public extension FixtureDemo {
  static let subagentIDs = ["a5e1f0c2b7d94a31", "a9c40d7e2f6b1853", "a3b8e61f0c2d7a49"]

  static func subagents(now: Date) -> [SubagentSummary] {
    [
      SubagentSummary(
        id: subagentIDs[0],
        title: "Review the middleware for reuse",
        agentType: "general-purpose",
        status: .running,
        activityLine: "$ rg -n \"requireSession\" src",
        startedAt: now.addingTimeInterval(-240),
        lastActivityAt: now.addingTimeInterval(-6)
      ),
      SubagentSummary(
        id: subagentIDs[1],
        title: "Check the cookie docs",
        agentType: "web-fetch",
        status: .done,
        startedAt: now.addingTimeInterval(-600),
        lastActivityAt: now.addingTimeInterval(-540)
      ),
      SubagentSummary(
        id: subagentIDs[2],
        title: "Run the auth tests in isolation",
        agentType: "general-purpose",
        status: .failed,
        startedAt: now.addingTimeInterval(-900),
        lastActivityAt: now.addingTimeInterval(-780)
      ),
    ]
  }

  static func subagentTranscripts(now: Date) -> [String: [TranscriptEntry]] {
    var counter = 0
    func entry(_ id: String, _ role: TranscriptEntry.Role, _ text: String, tool: String? = nil) -> TranscriptEntry {
      counter += 1
      return TranscriptEntry(
        id: "\(id)-\(counter)",
        role: role,
        text: text,
        toolName: tool,
        timestamp: now.addingTimeInterval(Double(counter * 20 - 600))
      )
    }
    let (review, docs, tests) = (subagentIDs[0], subagentIDs[1], subagentIDs[2])
    return [
      review: [
        entry(review, .user, "Look for code in src/ that duplicates the new auth middleware."),
        entry(review, .assistant, "I'll search for the old session checks."),
        entry(review, .tool, "rg -n \"requireSession\" src", tool: "Bash"),
      ],
      docs: [
        entry(docs, .user, "Confirm the SameSite default for session cookies."),
        entry(docs, .tool, "https://example.com/docs/cookies", tool: "WebFetch"),
        entry(docs, .assistant, "SameSite defaults to Lax. The middleware can keep it."),
      ],
      tests: [
        entry(tests, .user, "Run only the auth tests and report failures."),
        entry(tests, .tool, "npm test -- auth", tool: "Bash"),
        entry(tests, .assistant, "The test runner could not start: port 5432 is in use."),
      ],
    ]
  }
}
