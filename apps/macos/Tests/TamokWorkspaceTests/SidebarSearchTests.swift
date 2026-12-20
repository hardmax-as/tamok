import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SidebarSearchTests {
  @Test func queryMatchesMultiTokenCaseAndDiacriticInsensitively() {
    let empty = SidebarSearchQuery("   ")
    #expect(empty.isEmpty)
    #expect(empty.matches(fields: ["anything"]))

    let query = SidebarSearchQuery("  Søknad   rapport ")
    #expect(!query.isEmpty)
    #expect(query.tokens.count == 2)
    #expect(query.matches(fields: ["soknad", "Q4 Rapport"]))
    #expect(!query.matches(fields: ["soknad"]))
    #expect(!query.matches(fields: []))
  }

  @Test func matchesRepositoriesAndFoldersIncludingTabTitles() {
    let repoPath = "/Users/dev/src/tamok"
    let mainTree = WorktreeEntry(path: repoPath, branch: "main", isMain: true)
    let scrollTree = WorktreeEntry(
      path: "/Users/dev/wt/fix-sidebar-scroll",
      branch: "fix/sidebar-scroll",
      isMain: false
    )
    let tabTitles: [String: [String]] = [
      scrollTree.path: ["Smooth sidebar scroll", "Claude"],
      "/Users/dev/notes": ["Quarterly Finance Prep"],
    ]
    let repo = SidebarSearchMatcher.PlaceCandidate(
      path: repoPath, displayTitle: "Tamok", defaultTitle: "tamok", worktrees: [mainTree, scrollTree]
    )
    let folder = SidebarSearchMatcher.PlaceCandidate(
      path: "/Users/dev/notes", displayTitle: "Notes", defaultTitle: "notes", worktrees: []
    )
    #expect(SidebarSearchMatcher.matchesPlace(repo, tabTitlesByFolder: tabTitles, query: SidebarSearchQuery("tamok")))
    #expect(SidebarSearchMatcher.matchesPlace(
      repo,
      tabTitlesByFolder: tabTitles,
      query: SidebarSearchQuery("sidebar scroll")
    ))
    #expect(SidebarSearchMatcher.matchesPlace(
      repo,
      tabTitlesByFolder: tabTitles,
      query: SidebarSearchQuery("smooth sidebar")
    ))
    #expect(SidebarSearchMatcher.matchesPlace(
      folder,
      tabTitlesByFolder: tabTitles,
      query: SidebarSearchQuery("finance prep")
    ))
    #expect(!SidebarSearchMatcher.matchesPlace(
      repo,
      tabTitlesByFolder: tabTitles,
      query: SidebarSearchQuery("nonexistent-xyz")
    ))
  }

  @Test func matchesWorktreesByBranchAndTabTitle() {
    let mainTree = WorktreeEntry(path: "/Users/dev/src/tamok", branch: "main", isMain: true)
    let scrollTree = WorktreeEntry(
      path: "/Users/dev/wt/fix-sidebar-scroll",
      branch: "fix/sidebar-scroll",
      isMain: false
    )
    #expect(!SidebarSearchMatcher.matchesWorktree(
      mainTree,
      repoTitle: "Tamok",
      tabTitles: [],
      query: SidebarSearchQuery("sidebar scroll")
    ))
    #expect(SidebarSearchMatcher.matchesWorktree(
      scrollTree,
      repoTitle: "Tamok",
      tabTitles: ["Smooth sidebar scroll"],
      query: SidebarSearchQuery("smooth")
    ))
  }

  @Test func matchesOpenTabsAndPairedSessions() {
    let tab = SidebarSearchMatcher.TabCandidate(
      title: "Fix scroll jitter",
      customTitle: nil,
      conversationTitle: "Fix scroll jitter",
      folderPath: "/Users/dev/src/tamok",
      agentName: "Claude"
    )
    #expect(SidebarSearchMatcher.matchesOpenTab(tab, query: SidebarSearchQuery("claude jitter")))
    #expect(!SidebarSearchMatcher.matchesOpenTab(tab, query: SidebarSearchQuery("")))

    #expect(SidebarSearchMatcher.matchesPairedSession(
      title: "Refactor auth middleware", hostName: "studio-mac",
      folder: "/Users/dev/api", branch: "feat/oauth", query: SidebarSearchQuery("studio oauth")
    ))
    #expect(!SidebarSearchMatcher.matchesPairedSession(
      title: "Refactor auth middleware", hostName: "studio-mac",
      folder: "/Users/dev/api", branch: "feat/oauth", query: SidebarSearchQuery("unrelated")
    ))
  }

  @Test func matchesAndCapsPastConversationsAcrossAgents() {
    let now = Date()
    let conversations = [
      ResumableConversation(
        agent: .claude, conversationID: UUID().uuidString,
        title: "Sidebar search polish", folder: "/Users/dev/tamok", updatedAt: now
      ),
      ResumableConversation(
        agent: .codex, conversationID: UUID().uuidString,
        title: "Alchemy Cloudflare worker", folder: "/Users/dev/site", updatedAt: now.addingTimeInterval(-60)
      ),
      ResumableConversation(
        agent: .opencode, conversationID: "ses_abc123",
        title: "OpenCode permission check", folder: "/Users/dev/tamok", updatedAt: now.addingTimeInterval(-120)
      ),
    ]
    let byAgentAndFolder = SidebarSearchMatcher.matchingPastConversations(
      conversations, query: SidebarSearchQuery("opencode tamok")
    )
    #expect(byAgentAndFolder.map(\.conversationID) == ["ses_abc123"])

    let byTitle = SidebarSearchMatcher.matchingPastConversations(
      conversations, query: SidebarSearchQuery("alchemy cloudflare")
    )
    #expect(byTitle.count == 1 && byTitle[0].agent == .codex)

    let capped = SidebarSearchMatcher.matchingPastConversations(
      conversations, query: SidebarSearchQuery("tamok"), limit: 1
    )
    #expect(capped.count == 1)
    #expect(SidebarSearchMatcher.matchingPastConversations(conversations, query: SidebarSearchQuery("")).isEmpty)
  }

  @Test func sidebarSearchViewsRenderCleanlyInLightAndDarkAppearances() throws {
    let domain = "local.tamok.sidebar-search." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let root = URL(filePath: "/private/tmp/sidebar-search-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [], bundledHost: nil)
    let workspace = Workspace(defaults: defaults, local: local)
    let sampleTab = SidebarSearchMatcher.OpenTabMatch(
      shell: LocalShell(id: UUID(), folder: root.path, customTitle: "Design review", backend: .rosta),
      title: "Design review",
      folderName: root.lastPathComponent,
      agentMark: .claude
    )
    let samplePast = [
      ResumableConversation(
        agent: .gemini, conversationID: UUID().uuidString,
        title: "Benchmark OpenCode Desktop", folder: root.path, updatedAt: Date()
      ),
    ]

    for scheme in [ColorScheme.dark, ColorScheme.light] {
      let host = SidebarSearchPreviewHost(
        workspace: workspace, openTabs: [sampleTab], pastSessions: samplePast
      )
      .frame(width: 280, height: 340)
      .preferredColorScheme(scheme)
      let renderer = ImageRenderer(content: host)
      renderer.scale = 1
      #expect(renderer.cgImage != nil)
    }
  }
}

private struct SidebarSearchPreviewHost: View {
  let workspace: Workspace
  let openTabs: [SidebarSearchMatcher.OpenTabMatch]
  let pastSessions: [ResumableConversation]
  @State private var text = "review"
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 4) {
      SidebarSearchBar(text: $text, focused: $focused)
      List {
        SidebarSearchOpenTabsSection(workspace: workspace, matches: openTabs)
        SidebarSearchPastSessionsSection(
          workspace: workspace, matches: pastSessions, loading: false, onOpenFullSearch: {}
        )
        SidebarSearchEmptyState(query: "none", onClear: {}, onOpenFullSearch: {})
      }
    }
  }
}
