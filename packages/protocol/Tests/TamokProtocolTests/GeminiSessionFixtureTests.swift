import Foundation
@testable import TamokProtocol
import Testing

/// Live interactive Gemini (`agy`) session and transcript golden fixtures (TAM-238).
@Suite(.timeLimit(.minutes(5)))
struct GeminiSessionFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate
  static let conversationID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
  static let instanceID = UUID(uuid: (
    0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x43, 0x33, 0x84, 0x44, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55
  ))

  static var frames: [ServerFrame] {
    var session = SessionSummary(
      id: "zmx:supa-gemini~11111111-2222-4333-8444-555555555555~\(conversationID)",
      title: "Fix parser timeout",
      agent: "gemini",
      agentSessionID: conversationID,
      source: "zmx",
      cwd: "/Users/example/dev/app",
      state: .idle,
      statusSource: .stateFile,
      updatedAt: sampleDate,
      repoRoot: "/Users/example/dev/app",
      branch: "fix/parser-timeout",
      preview: "Updated the parser timeout to 5 seconds and verified the fix.",
      capabilities: [.readScreen, .readTranscript, .sendText, .sendKeys, .readTerminalHistory]
    )
    .withInboxRow(InboxRow(
      lastActivityAt: sampleDate.addingTimeInterval(-30),
      activityLine: "Updated the parser timeout to 5 seconds and verified the fix."
    ))
    .withModel(SessionModel(name: "gemini-4-neon", effort: "xhigh", observedAt: sampleDate))
    session.terminalInstance = instanceID

    var tool = TranscriptEntry(
      id: "step-1:tool:0",
      role: .tool,
      text: "swift test --filter ParserTests",
      toolName: "run_command",
      timestamp: sampleDate.addingTimeInterval(-45)
    )
    tool.toolResult = ToolResult(
      failed: false,
      endedAt: sampleDate.addingTimeInterval(-40),
      output: "All tests passed."
    )

    return [
      .snapshot(seq: 19, sessions: [session]),
      .transcript(
        sessionId: session.id,
        entries: [
          TranscriptEntry(
            id: "step-0", role: .user, text: "Run the unit tests and fix the timeout.",
            timestamp: sampleDate.addingTimeInterval(-60)
          ),
          tool,
          TranscriptEntry(
            id: "step-2", role: .assistant, text: "Updated the parser timeout to 5 seconds and verified the fix.",
            timestamp: sampleDate.addingTimeInterval(-30)
          ),
        ],
        replace: true
      ),
    ]
  }

  @Test func geminiFramesMatchGoldenFile() throws {
    try GoldenFixture.assert(Self.frames, file: "server-gemini-session.v1.json")
  }

  @Test func olderClientsDecodeGeminiSessionWithoutUnknownFields() throws {
    struct LegacySession: Decodable {
      let id: String
      let title: String
      let agent: String
      let source: String
      let capabilities: SessionCapabilities
    }
    guard case let .snapshot(_, sessions) = Self.frames[0], let first = sessions.first else {
      Issue.record("expected snapshot with Gemini session")
      return
    }
    let data = try WireCoding.wireEncoder().encode(first)
    let legacy = try WireCoding.decoder().decode(LegacySession.self, from: data)
    #expect(legacy.agent == "gemini")
    #expect(legacy.capabilities.contains([.readTranscript, .sendText, .sendKeys, .readScreen]))
  }
}
