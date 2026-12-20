import Foundation
import TamokProtocol

/// Synthetic local model inventory and past-session search results for Demo Mode (so users can explore both
/// features without pairing a Mac first). Fictional repos and paths only.
extension DemoHost {
  static func demoLocalModels(at now: Date) -> [LocalModelServer] {
    [
      LocalModelServer(
        provider: .ollama,
        models: [
          .init(
            "qwen3-coder:30b",
            state: .loaded,
            sizeBytes: 18_500_000_000,
            vramBytes: 19_200_000_000,
            expiresAt: now.addingTimeInterval(240)
          ),
          .init("llama3.3:70b", state: .installed, sizeBytes: 42_600_000_000),
        ]
      ),
      LocalModelServer(
        provider: .lmStudio,
        models: [
          .init("deepseek-r1-distill-32b", state: .installed, sizeBytes: 20_100_000_000),
        ]
      ),
    ]
  }

  func handleSearch(_ frame: ClientFrame) async {
    switch frame {
    case let .searchAgentSessions(id, query, scope):
      await handleSearchAgentSessions(requestId: id, query: query, scope: scope)
    case let .deleteAgentSearchIndex(id):
      await emit(.agentSearch(
        requestId: id,
        page: AgentSearchPage(enabled: true, indexLocation: "~/.local/share/tamok/search.sqlite", results: [])
      ))
    default:
      break
    }
  }

  func handleSearchAgentSessions(requestId: String, query: String, scope: AgentSearchScope) async {
    let now = Date()
    let allHits = Self.demoSearchHits(at: now)
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let filtered = allHits.filter { hit in
      let matchesScope: Bool = switch scope {
      case .all: true
      case let .worktree(path): hit.worktree == path || hit.folder == path
      case let .project(path): hit.project == path
      }
      guard matchesScope else { return false }
      guard !trimmed.isEmpty else { return true }
      return hit.title.lowercased().contains(trimmed)
        || hit.snippet.lowercased().contains(trimmed)
        || hit.project.lowercased().contains(trimmed)
        || hit.agent.rawValue.lowercased().contains(trimmed)
    }
    let page = AgentSearchPage(
      enabled: true,
      indexLocation: "~/.local/share/tamok/search.sqlite",
      results: filtered
    )
    await emit(.agentSearch(requestId: requestId, page: page))
  }

  private static func demoSearchHits(at now: Date) -> [AgentSearchHit] {
    [
      AgentSearchHit(
        title: "Fix login redirect loop",
        snippet: "Validate same-origin returnTo paths before redirecting after sign-in.",
        agent: .claude,
        folder: "/Users/demo/dev/webshop",
        worktree: "/Users/demo/dev/webshop",
        project: "/Users/demo/dev/webshop",
        messageCount: 18,
        lastActivity: now.addingTimeInterval(-3600),
        sessionId: UUID(uuidString: "11111111-1111-4111-8111-111111111101") ?? UUID()
      ),
      AgentSearchHit(
        title: "Pick a cache backend",
        snippet: "Compare Redis vs in-memory LRU cache latency for the API gateway.",
        agent: .claude,
        folder: "/Users/demo/dev/api/.worktrees/cache",
        worktree: "/Users/demo/dev/api/.worktrees/cache",
        project: "/Users/demo/dev/api",
        messageCount: 12,
        lastActivity: now.addingTimeInterval(-14400),
        sessionId: UUID(uuidString: "11111111-1111-4111-8111-111111111102") ?? UUID()
      ),
      AgentSearchHit(
        title: "Refactor config parser",
        snippet: "Add strict schema validation and structured error spans to Parser.swift.",
        agent: .codex,
        folder: "/Users/demo/dev/api",
        worktree: "/Users/demo/dev/api",
        project: "/Users/demo/dev/api",
        messageCount: 24,
        lastActivity: now.addingTimeInterval(-86400),
        sessionId: UUID(uuidString: "11111111-1111-4111-8111-111111111103") ?? UUID()
      ),
      AgentSearchHit(
        title: "Write release notes",
        snippet: "Summarize macOS Workspace and iPhone highlights for the upcoming release.",
        agent: .claude,
        folder: "/Users/demo/dev/docs",
        worktree: "/Users/demo/dev/docs",
        project: "/Users/demo/dev/docs",
        messageCount: 9,
        lastActivity: now.addingTimeInterval(-172_800),
        sessionId: UUID(uuidString: "11111111-1111-4111-8111-111111111104") ?? UUID()
      ),
    ]
  }
}
