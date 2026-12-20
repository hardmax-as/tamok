import AppKit
import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalAgentTitleAndSidebarTests {
  @Test func classifiesGeminiAndAgyInvocations() {
    let resumeID = UUID().uuidString.lowercased()

    // Antigravity (`agy`) interactive vs non-interactive invocations.
    let agy = LocalTitleProcess.classify(executablePath: "/Users/me/.local/bin/agy", arguments: ["agy"])
    #expect(agy == .init(executable: "agy", agent: .gemini, resumedGeminiID: nil))

    let agyResume = LocalTitleProcess.classify(
      executablePath: "/Users/me/.local/bin/agy",
      arguments: ["agy", "--model", "gemini-4", "--resume", resumeID.uppercased(), "-i", "explain --print usage"]
    )
    #expect(agyResume == .init(executable: "agy", agent: .gemini, resumedGeminiID: resumeID))

    for nonInteractive in [
      ["agy", "--print", "hi"],
      ["agy", "-p=hi"],
      ["agy", "models"],
      ["agy", "--version"],
    ] {
      let result = LocalTitleProcess.classify(executablePath: "/Users/me/.local/bin/agy", arguments: nonInteractive)
      #expect(result.agent == nil, "Expected non-interactive for \(nonInteractive)")
    }
    #expect(LocalTitleProcess.classify(executablePath: "/Users/me/.local/bin/agy", arguments: nil).agent == nil)

    // Google Gemini CLI interactive vs print mode.
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/gemini", arguments: ["gemini"]
    ).agent == .gemini)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/gemini", arguments: ["gemini", "-p", "hello"]
    ).agent == nil)
  }

  @Test func classifiesClaudeCodexOpenCodeAndScriptWrappers() {
    // Claude native, version-named, and node-wrapped invocations.
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/claude", arguments: ["claude"]
    ).agent == .claude)
    #expect(LocalTitleProcess.classify(
      executablePath: "/Users/me/.local/share/claude/versions/2.1.30", arguments: ["2.1.30"]
    ).agent == .claude)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/node",
      arguments: ["node", "--no-warnings", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"]
    ).agent == .claude)

    // Codex interactive vs service, including node wrapper.
    #expect(LocalTitleProcess.classify(executablePath: "/opt/homebrew/bin/codex", arguments: ["codex"]).agent == .codex)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/codex", arguments: ["codex", "app-server"]
    ).agent == nil)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/node",
      arguments: ["node", "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex"]
    ).agent == .codex)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/node",
      arguments: ["node", "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex", "mcp-server"]
    ).agent == nil)

    // OpenCode interactive vs subcommand, including bun wrapper.
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/opencode", arguments: ["opencode"]
    ).agent == .opencode)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/opencode", arguments: ["opencode", "run", "hi"]
    ).agent == nil)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/bun", arguments: ["bun", "/Users/me/.opencode/bin/opencode"]
    ).agent == .opencode)

    // Plain shell and generic node scripts do not match any agent.
    #expect(LocalTitleProcess.classify(executablePath: "/bin/zsh", arguments: ["-zsh"]).agent == nil)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/node", arguments: ["node", "server.js"]
    ).agent == nil)
  }

  @Test func classifiesInteractivePiProcessesAndRejectsNonInteractiveModes() {
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/pi", arguments: ["pi"]
    ).agent == .pi)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/pi", arguments: ["pi", "--session", "abc", "--", "--print"]
    ).agent == .pi)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/pi", arguments: ["pi", "update", "pi"]
    ).agent == nil)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/pi", arguments: ["pi", "--mode", "rpc"]
    ).agent == nil)
    #expect(LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/node",
      arguments: ["node", "/usr/local/lib/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"]
    ).agent == .pi)
  }

  @Test func resolvesTabTitlesWithFallbackAndGeminiMetadata() {
    #expect(LocalConversationTitle.fallbackLabel(for: .gemini) == "Gemini")
    #expect(LocalConversationTitle.fallbackLabel(for: .claude) == "Claude")
    #expect(LocalConversationTitle.fallbackLabel(for: .codex) == "Codex")
    #expect(LocalConversationTitle.fallbackLabel(for: .opencode) == "OpenCode")
    #expect(LocalConversationTitle.fallbackLabel(for: .pi) == "Pi")
    #expect(LocalConversationTitle.fallbackLabel(for: .shell) == nil)

    for generic in ["Gemini", "Gemini CLI", "Antigravity", "agy", "OpenCode", "OpenCode CLI", "Pi", "Pi CLI"] {
      #expect(LocalConversationTitle.clean(generic) == nil)
    }

    #expect(
      LocalTerminalTitle.resolve(metadata: "Fix sidebar", emitted: "Other", agent: .gemini)
        == .init(title: "Fix sidebar", agent: .gemini)
    )
    #expect(
      LocalTerminalTitle.resolve(metadata: nil, emitted: "OSC title", agent: .opencode)
        == .init(title: "OSC title", agent: .opencode)
    )
    #expect(
      LocalTerminalTitle.resolve(metadata: nil, emitted: nil, agent: .gemini)
        == .init(title: "Gemini", agent: .gemini)
    )
    #expect(
      LocalTerminalTitle.resolve(metadata: nil, emitted: nil, agent: nil)
        == .init(title: nil, agent: nil)
    )

    let id = UUID().uuidString.lowercased()
    let other = UUID().uuidString.lowercased()
    let base = URL(filePath: "/Users/me/.gemini/antigravity-cli")
    let lsof = Data(
      "p123\0f12\0au\0tREG\0n\(base.path)/presence/\(id).lock\0f13\0ar\0tREG\0n\(base.path)/brain/\(other)/notes.md\0"
        .utf8
    )
    #expect(LocalConversationTitle.geminiOpenConversationID(in: lsof, baseDirectory: base) == id)

    let ambiguous = Data(
      "p123\0f12\0au\0tREG\0n\(base.path)/presence/\(id).lock\0f13\0au\0tREG\0n\(base.path)/presence/\(other).lock\0"
        .utf8
    )
    #expect(LocalConversationTitle.geminiOpenConversationID(in: ambiguous, baseDirectory: base) == nil)

    let brainOnly = Data("p123\0f14\0ar\0tREG\0n\(base.path)/brain/\(id)/transcript.jsonl\0".utf8)
    #expect(LocalConversationTitle.geminiOpenConversationID(in: brainOnly, baseDirectory: base) == id)

    let metadata = Data("""
    {
      "conversations": {
        "\(id)": { "summary": { "Title": "Fix macOS tab titles" } },
        "\(other)": { "summary": { "Title": "Gemini" } }
      }
    }
    """.utf8)
    #expect(LocalConversationTitle.geminiTitle(for: id.uppercased(), metadata: metadata) == "Fix macOS tab titles")
    #expect(LocalConversationTitle.geminiTitle(for: other, metadata: metadata) == nil)
  }

  @Test func liveDetectedAgentMarksReachTabsAndSidebarAggregation() throws {
    let domain = "test-live-agents-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let folder = "/tmp/tamok-notes"
    let worktree = "/tmp/tamok-repo-feat"
    let repo = "/tmp/tamok-repo"
    let shellA = LocalShell(id: UUID(), folder: folder)
    let shellB = LocalShell(id: UUID(), folder: worktree)
    try defaults.set(JSONEncoder().encode([shellA, shellB]), forKey: "local.sessions")

    let local = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    let workspace = Workspace(local: local)
    let ownerA = UUID()
    let ownerB = UUID()
    let staleOwner = UUID()
    defer {
      LocalLiveAgents.shared.set(nil, for: shellA.id, owner: ownerA)
      LocalLiveAgents.shared.set(nil, for: shellB.id, owner: ownerB)
    }

    LocalLiveAgents.shared.set(.gemini, for: shellA.id, owner: ownerA)
    LocalLiveAgents.shared.set(.opencode, for: shellB.id, owner: ownerB)
    // A stale attachment stopping must not clear the newer attachment's mark.
    LocalLiveAgents.shared.set(nil, for: shellA.id, owner: staleOwner)

    #expect(shellA.mark == .gemini)
    #expect(shellB.mark == .opencode)

    let pane = WorkspaceLayout.Pane(key: Workspace.key(for: shellA.id))
    #expect(workspace.agentMark(for: pane) == .gemini)
    #expect(workspace.runningAgents(in: folder) == [.gemini])
    #expect(workspace.runningAgents(in: [repo, worktree]) == [.opencode])
    #expect(workspace.runningAgents(in: [folder, repo, worktree]) == [.gemini, .opencode])
    #expect(LocalRepositoryRows.accessibleName("notes", agents: [.gemini]) == "notes, Gemini running")
    #expect(LocalRepositoryRows.accessibleName("notes", agents: []) == nil)

    LocalLiveAgents.shared.set(nil, for: shellA.id, owner: ownerA)
    #expect(shellA.mark == nil)
    #expect(workspace.agentMark(for: pane) == nil)
    #expect(workspace.runningAgents(in: folder).isEmpty)
  }

  @Test func sidebarOmitsRedundantLocalTerminalsSection() throws {
    let domain = "test-no-local-terminals-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let folder = "/tmp/tamok-sidebar-check"
    let shell = LocalShell(id: UUID(), folder: folder, agent: .claude)
    try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")
    defaults.set([folder], forKey: "local.folders")

    let local = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    let workspace = Workspace(local: local)
    workspace.chooseFolder(folder)

    let host = NSHostingView(
      rootView: List {
        LocalRepositoryRows(workspace: workspace, local: local)
      }
      .frame(width: 260, height: 420)
    )
    host.layoutSubtreeIfNeeded()

    let labels = collectTextAndAccessibilityLabels(from: host)
    #expect(!labels.contains("Local Terminals"))
  }

  @Test func worktreeRowCentersBranchIconVerticallyAcrossMultiLineRows() {
    #expect(WorktreeRowView.rowAlignment == .center)
    let multiLine = WorktreeRow(path: "/dev/tamok", branch: "main", isDefault: true, title: "main")
    let status = WorktreeRowStatus(
      changes: LineChanges(added: 12, removed: 4),
      pullRequest: PullRequestBadge(number: 265, state: .open, checks: .passing),
      agents: [.gemini, .claude],
      activity: CheckoutActivity(idle: false, unseen: .activity)
    )
    let renderer = ImageRenderer(
      content: WorktreeRowView(row: multiLine, status: status, selected: true) {}
        .frame(width: 280)
        .padding(8)
    )
    renderer.scale = 2
    #expect(renderer.cgImage != nil)
  }

  @Test func batchZmxListParserAndBackgroundLiveAgentsRespectAttachedPrecedence() {
    let parsed = LocalTitleProcess.listedChildren(
      from: """
      name=supa-one\tpid=1234\tclients=1
      name=supa-bad\tpid=9999\terr=dead
        name=supa-two\tpid=5678\tclients=0
      """
    )
    #expect(parsed == ["supa-one": 1234, "supa-two": 5678])

    let id = UUID()
    let bgOwner = UUID()
    let attachedOwner = UUID()
    defer {
      LocalLiveAgents.shared.set(nil, for: id, owner: attachedOwner)
      LocalLiveAgents.shared.setBackground(nil, for: id, owner: bgOwner)
    }

    LocalLiveAgents.shared.setBackground(.gemini, for: id, owner: bgOwner)
    #expect(LocalLiveAgents.shared.mark(for: id) == .gemini)

    // Attached observer overrides background probe; subsequent background probe cannot clobber it.
    LocalLiveAgents.shared.set(.claude, for: id, owner: attachedOwner)
    #expect(LocalLiveAgents.shared.mark(for: id) == .claude)
    LocalLiveAgents.shared.setBackground(.codex, for: id, owner: bgOwner)
    #expect(LocalLiveAgents.shared.mark(for: id) == .claude)

    // Trailing slash normalizes cleanly for sidebar path matching.
    #expect(LocalWorkspace.normalizedSidebarPath("/tmp/demo/") == LocalWorkspace.normalizedSidebarPath("/tmp/demo"))
  }

  private func collectTextAndAccessibilityLabels(from view: NSView) -> [String] {
    var result: [String] = []
    if let label = view.accessibilityLabel(), !label.isEmpty {
      result.append(label)
    }
    if let title = view.accessibilityTitle(), !title.isEmpty {
      result.append(title)
    }
    if let textField = view as? NSTextField, !textField.stringValue.isEmpty {
      result.append(textField.stringValue)
    }
    for subview in view.subviews {
      result += collectTextAndAccessibilityLabels(from: subview)
    }
    return result
  }
}
