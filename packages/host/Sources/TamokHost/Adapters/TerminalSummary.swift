import Foundation
import TamokProtocol

/// The session row every terminal adapter builds the same way from a pane and what the agent enrichers say,
/// so status maps identically everywhere (TAM-51: Zellij, WezTerm, kitty, cmux).
struct TerminalSummary {
  var id: String
  var source: String
  /// The agent found in the pane's process tree, or nil for a plain shell.
  var agent: AgentKind?
  /// Extended coding-agent ID from `AgentCatalog` when no rich adapter matched.
  var detectedAgent: String?
  var enrichment: AgentEnrichment?
  var cwd: String?
  /// The tool's own title for the pane, when it says something (nil for a default title).
  var paneTitle: String?
  /// Last resort when there is neither a title nor a cwd (for example "work:terminal_0").
  var placeholder: String
  var created: Date?
  var capabilities: SessionCapabilities = [.readScreen, .sendText, .sendKeys]

  var state: SessionState {
    enrichment?.state ?? (agent == nil ? .idle : .unknown)
  }

  var needsScreen: Bool {
    (agent == .codex && state == .unknown)
      || (agent == .gemini && (state == .unknown || enrichment?.transcriptPath == nil))
      || (enrichment?.activityLine == nil && state == .working && agent != nil)
  }

  func make(worktrees: WorktreeResolver, screen: String? = nil) async -> SessionSummary {
    let resolution = if let cwd {
      await worktrees.resolve(cwd: cwd)
    } else {
      WorktreeResolver.Resolution()
    }
    var capabilities = capabilities
    if enrichment?.transcriptPath != nil {
      capabilities.insert(.readTranscript)
    }
    let title = paneTitle.map { $0.oneLine(limit: WireLimits.maxPreviewCharacters) }
    let fallback = title.flatMap { $0.isEmpty ? nil : $0 }
      ?? cwd.map { ($0 as NSString).lastPathComponent } ?? placeholder
    let workingLine: String? = switch agent {
    case .codex where state == .unknown:
      screen.flatMap(ScreenActivity.codexWorkingLine)
    case .gemini where state == .unknown || enrichment?.transcriptPath == nil:
      screen.flatMap(ScreenActivity.geminiWorkingLine)
    default:
      nil
    }
    let activityLine = enrichment?
      .activityLine ?? workingLine ?? (state == .working ? screen.flatMap(ScreenActivity.statusLine) : nil)
    var summary = SessionSummary(
      id: id,
      title: enrichment?.title ?? String(fallback.prefix(WireLimits.maxPreviewCharacters)),
      agent: agent?.rawValue ?? detectedAgent ?? "shell",
      agentSessionID: enrichment?.agentSessionID,
      source: source,
      cwd: cwd,
      state: workingLine == nil ? state : .working,
      statusSource: enrichment?.statusSource ?? .heuristic,
      updatedAt: enrichment?.updatedAt ?? created ?? Date(),
      repoRoot: resolution.repoRoot,
      branch: resolution.branch,
      preview: enrichment?.preview,
      capabilities: capabilities
    ).withInboxRow(InboxRow(lastActivityAt: enrichment?.lastActivityAt, activityLine: activityLine))
      .withSubagents(enrichment?.subagents).withModel(enrichment?.model)
    if enrichment?.backgroundShellsAfterTurn == true {
      summary.backgroundWork = true
    }
    return summary
  }
}

extension AgentEnrichment {
  /// The agent's transcript through its enricher; `notSupported` when it has none.
  func transcript(
    limit: Int,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    pi: PiEnricher = PiEnricher(),
    kimi: KimiEnricher = KimiEnricher()
  ) async throws -> [TranscriptEntry] {
    guard let path = transcriptPath else { throw SourceError.notSupported }
    switch agent {
    case .claude: return await claude.transcript(path: path, limit: limit)
    case .codex: return await codex.transcript(path: path, limit: limit)
    case .gemini: return await gemini.transcript(path: path, limit: limit)
    case .pi: return await pi.transcript(path: path, limit: limit)
    case .kimi: return await kimi.transcript(path: path, limit: limit)
    case .opencode: throw SourceError.notSupported
    }
  }
}
