import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ModelCommandTests {
  @Test func readsScrubbedRealAgentRecords() throws {
    let claude = try #require(ClaudeParsers.sessionModel(Fixture.data("real/claude/model-effort.jsonl")))
    #expect(claude.name == "claude-opus-5-5")
    #expect(claude.effort == "high")
    #expect(claude.observedAt != nil)
    let codex = try #require(CodexParsers.sessionModel(Fixture.data("real/codex/model-effort.jsonl")))
    #expect(codex.name == "gpt-6.2-astra")
    #expect(codex.effort == "high")
    #expect(codex.observedAt != nil)
  }

  @Test func lastMainRecordWinsAndMissingEffortIsUnknown() {
    let claude = Data("""
    {"type":"assistant","effort":"high","message":{"model":"opus"}}
    {"type":"assistant","perTurnEffort":"high","message":{"model":"sonnet"}}
    {"type":"assistant","isSidechain":true,"effort":"low","message":{"model":"haiku"}}
    {"type":"assistant","message":{"model":"<synthetic>"}}
    """.utf8)
    #expect(ClaudeParsers.sessionModel(claude) == SessionModel(name: "sonnet"))
    let codex = Data("""
    {"type":"session_meta","payload":{"model_provider":"openai"}}
    {"type":"turn_context","payload":{"model":"gpt-6-astra","effort":"high"}}
    {"type":"turn_context","payload":{"model":"gpt-6-sol"}}
    """.utf8)
    #expect(CodexParsers.sessionModel(codex) == SessionModel(name: "gpt-6-sol"))
    #expect(CodexParsers
      .sessionModel(Data(#"{"type":"session_meta","payload":{"model_provider":"openai"}}"#.utf8)) == nil)
  }

  @Test func codexCommandBytesAreSeparateAndSessionScoped() throws {
    let model = try ModelCommand.text(agent: "codex", change: ModelChange(field: .model, value: "gpt-6-sol"))
    let effort = try ModelCommand.text(agent: "codex", change: ModelChange(field: .effort, value: "high"))
    #expect(ZmxParsers.textChunks(model) == ["\u{1B}[200~/model gpt-6-sol\u{1B}[201~", "\r"])
    #expect(ZmxParsers.textChunks(effort) == ["\u{1B}[200~/model --reasoning=high\u{1B}[201~", "\r"])
  }

  @Test(arguments: [
    "",
    "a\nb",
    "x\r/model opus",
    "a;b",
    "$(id)",
    "`id`",
    "a b",
    "x\u{1B}[201~",
    "模型",
    "--speed:fast",
    String(repeating: "x", count: 129),
  ])
  func rejectsInjection(_ value: String) {
    #expect(throws: WireError.self) {
      try ModelCommand.text(agent: "codex", change: ModelChange(field: .model, value: value))
    }
  }

  @Test func claudeAndGeminiCommandsAndUnsupportedAgentRefusal() throws {
    let claudeModel = try ModelCommand.text(agent: "claude", change: ModelChange(field: .model, value: "sonnet"))
    let claudeEffort = try ModelCommand.text(agent: "claude", change: ModelChange(field: .effort, value: "high"))
    #expect(ZmxParsers.textChunks(claudeModel) == ["\u{1B}[200~/model sonnet\u{1B}[201~", "\r"])
    #expect(ZmxParsers.textChunks(claudeEffort) == ["\u{1B}[200~/effort high\u{1B}[201~", "\r"])

    let geminiModel = try ModelCommand.text(
      agent: "gemini", change: ModelChange(field: .model, value: "gemini-4-neon-xhigh")
    )
    let geminiSlash = try ModelCommand.text(
      agent: "gemini", change: ModelChange(field: .model, value: "google/gemini-4-carbon")
    )
    let geminiEffort = try ModelCommand.text(agent: "gemini", change: ModelChange(field: .effort, value: "medium"))
    #expect(ZmxParsers.textChunks(geminiModel) == ["\u{1B}[200~/model gemini-4-neon-xhigh\u{1B}[201~", "\r"])
    #expect(ZmxParsers.textChunks(geminiSlash) == ["\u{1B}[200~/model google/gemini-4-carbon\u{1B}[201~", "\r"])
    #expect(ZmxParsers.textChunks(geminiEffort) == ["\u{1B}[200~/effort medium\u{1B}[201~", "\r"])

    // Gemini rejects colons, traversal and control characters strictly.
    for rejected in ["provider:model", "a..b", "a//b", "trailing/", "a\n/exit", "a;ls"] {
      #expect(throws: WireError.self) {
        try ModelCommand.text(agent: "gemini", change: ModelChange(field: .model, value: rejected))
      }
    }

    // OpenCode V2 supports live model switching directly via `/api/session/{id}/model`, not reasoning effort.
    #expect(try ModelCommand.text(
      agent: "opencode", change: ModelChange(field: .model, value: "anthropic/claude-sonnet-4-6")
    ) == "anthropic/claude-sonnet-4-6")
    do {
      _ = try ModelCommand.text(agent: "opencode", change: ModelChange(field: .effort, value: "high"))
      Issue.record("OpenCode effort switch must fail closed")
    } catch let error as WireError {
      #expect(error.code == .notSupported)
    }

    // Unsupported agents fail closed with .notSupported.
    do {
      _ = try ModelCommand.text(agent: "shell", change: ModelChange(field: .model, value: "sonnet"))
      Issue.record("Unsupported agent must fail closed")
    } catch let error as WireError {
      #expect(error.code == .notSupported)
    }
  }

  @Test func onlyAnExactSessionOnlyScreenNoticeConfirms() {
    #expect(ModelScreen.confirmations("• Model changed to gpt-6-sol high for this session only") == [
      SessionModel(name: "gpt-6-sol", effort: "high"),
    ])
    #expect(ModelScreen.confirmations("Model changed to gpt-6-sol high").isEmpty)
    #expect(ModelScreen.confirmations("Quote: Model changed to gpt-6-sol high for this session only").isEmpty)
    #expect(ModelScreen.confirmations("Model changed to gpt-6-sol invented for this session only").isEmpty)
    #expect(ModelScreen.confirmations("Model changed to gpt-6-sol default for this session only").first?.effort == nil)

    // Claude screen notices (with optional ANSI and box prefix) and fail-closed prose.
    #expect(ModelScreen.confirmations("  ⎿  Set model to sonnet (claude-sonnet-4-6)", agent: "claude") == [
      SessionModel(name: "claude-sonnet-4-6"),
    ])
    #expect(ModelScreen.confirmations("\u{1B}[32mSet model to opus\u{1B}[0m", agent: "claude") == [
      SessionModel(name: "opus"),
    ])
    #expect(ModelScreen.confirmations("Kept model as Sonnet 4.6", agent: "claude") == [
      SessionModel(name: "claude-sonnet-4-6"),
    ])
    #expect(ModelScreen.confirmations("  ⎿  Set effort level to high", agent: "claude") == [
      SessionModel(name: nil, effort: "high"),
    ])
    // Claude Code 2.1.358 saves both as the default for new sessions and says so (real screens, 1 Jan 2027).
    #expect(ModelScreen.confirmations(
      "  ⎿ \u{A0}\u{1B}[0mSet model to \u{1B}[0m\u{1B}[38;5;153mHaiku 5.5\u{1B}[0m"
        + " and saved as your default for new sessions",
      agent: "claude"
    ) == [SessionModel(name: "claude-haiku-5-5")])
    #expect(ModelScreen.confirmations(
      "  ⎿ \u{A0}Set effort level to low (saved as your default for new sessions): Quick, straightforward",
      agent: "claude"
    ) == [SessionModel(name: nil, effort: "low")])
    #expect(ModelScreen.confirmations("Quote: Set model to sonnet", agent: "claude").isEmpty)
    #expect(ModelScreen.confirmations("Set model to Not logged in", agent: "claude").isEmpty)

    // Gemini (`agy`) screen notices (slugs, display labels, effort) and fail-closed prose.
    #expect(ModelScreen.confirmations("• Model set to gemini-4-neon-xhigh", agent: "gemini") == [
      SessionModel(name: "gemini-4-neon", effort: "xhigh"),
    ])
    #expect(ModelScreen.confirmations("Model set to Gemini 4 Carbon (Medium)", agent: "gemini") == [
      SessionModel(name: "gemini-4-carbon", effort: "medium"),
    ])
    #expect(ModelScreen.confirmations("Model set to Orchestrator (Neon): A plans, B executes", agent: "gemini") == [
      SessionModel(name: "gemini-pro-orchestrator-neon"),
    ])
    #expect(ModelScreen.confirmations("Model already set to Gemini 4 Hydrogen (High)", agent: "gemini") == [
      SessionModel(name: "gemini-4-hydrogen", effort: "high"),
    ])
    #expect(ModelScreen.confirmations("Effort set to low", agent: "gemini") == [
      SessionModel(name: nil, effort: "low"),
    ])
    #expect(ModelScreen.confirmations("Quote: Model set to gemini-4-neon", agent: "gemini").isEmpty)
    #expect(ModelScreen.confirmations("Model set to unknown", agent: "gemini").isEmpty)
  }
}
