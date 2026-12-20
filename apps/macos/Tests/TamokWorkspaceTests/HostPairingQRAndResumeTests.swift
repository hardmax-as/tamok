import Foundation
import SQLite3
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HostPairingQRAndResumeTests {
  @Test func pairingOutputParsesCodeHostURLAndRendersQRCode() throws {
    let stdout = """
    Pairing code: ABCD-2345  (one use, expires 01:45)
    Host URL:     https://studio.tailnet.ts.net:8443
    """
    let payload = try #require(HostPairingQRPayload.parse(stdout))
    #expect(payload.formattedCode == "ABCD-2345")
    #expect(payload.rawCode == "ABCD2345")
    #expect(payload.hostURL == "https://studio.tailnet.ts.net:8443")
    #expect(payload.expiresNote == "one use, expires 01:45")
    #expect(payload.link.string == "tamok://pair?host=https://studio.tailnet.ts.net:8443&code=ABCD2345")

    let image = try #require(HostPairingQRRenderer.render(payload.link.string, dimension: 200))
    #expect(image.width >= 100 && image.width == image.height)

    // Refuse non-HTTPS or loopback-only output.
    let loopbackOnly = """
    Pairing code: ABCD-2345  (one use, expires 01:45)
    Host URL:     http://127.0.0.1:41234  (this Mac only)
    """
    #expect(HostPairingQRPayload.parse(loopbackOnly) == nil)
    #expect(HostPairingQRPayload.parse("Pairing code: bad$code\nHost URL: https://a.ts.net") == nil)
  }

  @Test func scannerReadsRecentConversationsAcrossAllFiveAgents() async throws {
    let temp = FileManager.default.temporaryDirectory
      .appending(path: "tamok-resume-scan-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    let claudeID = "11111111-1111-1111-1111-111111111111"
    let codexID = "22222222-2222-2222-2222-222222222222"
    let geminiID = "33333333-3333-3333-3333-333333333333"
    let piID = "44444444-4444-4444-4444-444444444444"
    let openCodeID = "ses_01EXAMPLE99"

    try writeClaudeFixture(home: temp, id: claudeID)
    try writeCodexFixture(home: temp, id: codexID)
    try writeGeminiFixture(home: temp, id: geminiID)
    try writePiFixture(home: temp, id: piID)
    try writeOpenCodeFixture(home: temp, id: openCodeID)

    let items = await ResumeConversationScanner(home: temp).scan()
    let byAgent = Dictionary(uniqueKeysWithValues: items.map { ($0.agent, $0) })

    #expect(byAgent[.claude]?.conversationID == claudeID)
    #expect(byAgent[.claude]?.title == "Audit networking layer")
    #expect(byAgent[.codex]?.conversationID == codexID)
    #expect(byAgent[.codex]?.title == "Fix terminal scrollback")
    #expect(byAgent[.gemini]?.conversationID == geminiID)
    #expect(byAgent[.gemini]?.title == "Plan architecture release")
    #expect(byAgent[.opencode]?.conversationID == openCodeID)
    #expect(byAgent[.opencode]?.title == "Verify OpenCode control")
    #expect(byAgent[.pi]?.conversationID == piID)
    #expect(byAgent[.pi]?.title == "Implement Pi enricher")

    #expect(ResumableAgent.claude.resumeArguments(for: claudeID) == ["--resume", claudeID])
    #expect(ResumableAgent.codex.resumeArguments(for: codexID) == ["resume", codexID])
    #expect(ResumableAgent.gemini.resumeArguments(for: geminiID) == ["--resume", geminiID])
    #expect(ResumableAgent.opencode.resumeArguments(for: openCodeID) == ["--session", openCodeID])
    #expect(ResumableAgent.pi.resumeArguments(for: piID) == ["--session", piID])
  }

  private func writeClaudeFixture(home: URL, id: String) throws {
    let dir = home.appending(path: ".claude/projects/sample", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let jsonl = """
    {"cwd":"/tmp/demo","sessionId":"\(id)","message":{"role":"user","content":"Hello"}}
    {"customTitle":"Audit networking layer"}
    """
    try Data(jsonl.utf8).write(to: dir.appending(path: "\(id).jsonl"))
  }

  private func writeCodexFixture(home: URL, id: String) throws {
    let dir = home.appending(path: ".codex/sessions/2026/12/12", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let rollout = """
    {"type":"session_meta","payload":{"id":"\(id)","cwd":"/tmp/demo"}}
    """
    try Data(rollout.utf8).write(to: dir.appending(path: "rollout-\(id).jsonl"))
    let index = """
    {"id":"\(id)","thread_name":"Fix terminal scrollback","updated_at":"2026-12-12T22:00:00Z"}
    """
    try Data(index.utf8).write(to: home.appending(path: ".codex/session_index.jsonl"))
  }

  private func writeGeminiFixture(home: URL, id: String) throws {
    let dir = home.appending(path: ".gemini/antigravity-cli/cache", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let payload = """
    {"conversations":{"\(id)":{"is_internal":false,"last_modified_time":"2026-12-12T22:00:00Z",\
    "summary":{"Title":"Plan architecture release","WorkspaceURIs":["file:///tmp/demo"],\
    "UpdatedAt":"2026-12-12T22:00:00Z","Internal":false,"Archived":false}}}}
    """
    try Data(payload.utf8).write(to: dir.appending(path: "conversation_metadata.json"))
  }

  private func writePiFixture(home: URL, id: String) throws {
    let dir = home.appending(path: ".pi/agent/sessions/--tmp-demo--", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let jsonl = """
    {"type":"session","id":"\(id)","cwd":"/tmp/demo","timestamp":"2026-12-12T22:00:00Z"}
    {"type":"message","message":{"role":"user","content":[{"type":"text","text":"Implement Pi enricher"}]}}
    """
    try Data(jsonl.utf8).write(to: dir.appending(path: "2026-12-12_\(id).jsonl"))
  }

  private func writeOpenCodeFixture(home: URL, id: String) throws {
    let dir = home.appending(path: ".local/share/opencode", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dbURL = dir.appending(path: "opencode.db")
    var db: OpaquePointer?
    #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    let ddl = """
    CREATE TABLE session_v2 (id TEXT, directory TEXT, title TEXT, time_updated INTEGER, time_archived INTEGER);
    INSERT INTO session_v2 VALUES ('\(id)', '/tmp/demo', 'Verify OpenCode control', 1797100000000, NULL);
    """
    #expect(sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK)
  }

  @Test @MainActor func resumeLauncherMatchesAlreadyOpenTabInsteadOfDuplicating() {
    let sharedID = "11111111-2222-4333-8444-555555555555"
    let first = LocalShell(id: UUID(), folder: "/Users/example/repo", rostaSession: "r-aaaa111111")
    let second = LocalShell(id: UUID(), folder: "/Users/example/repo", rostaSession: "r-bbbb222222")
    let item = ResumableConversation(
      agent: .claude,
      conversationID: sharedID,
      title: "Fix login redirect",
      folder: "/Users/example/repo",
      updatedAt: .now
    )
    let matched = ResumeConversationLauncher.matchingOpenShell(
      for: item,
      shells: [second, first]
    ) { shell in
      if shell.id == first.id {
        return SessionSummary(
          id: "keeper_r-aaaa111111",
          title: "Fix login redirect",
          agent: "claude",
          agentSessionID: sharedID.uppercased(),
          source: "keeper",
          cwd: "/Users/example/repo",
          state: .working,
          statusSource: .stateFile,
          updatedAt: .now
        )
      }
      return SessionSummary(
        id: "keeper_r-bbbb222222",
        title: "Other task",
        agent: "codex",
        agentSessionID: sharedID,
        source: "keeper",
        cwd: "/Users/example/repo",
        state: .idle,
        statusSource: .stateFile,
        updatedAt: .now
      )
    }
    #expect(matched?.id == first.id)
  }
}
