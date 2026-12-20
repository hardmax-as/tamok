import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Continuing an opened SupaCode tab's conversation in a new Workspace terminal (TAM-225): only after the user stopped
/// the agent, and never while any session on this Mac still reports that conversation.
@Suite(.timeLimit(.minutes(5)))
struct SupaCodeContinueTests {
  static let tab = UUID(uuidString: "11111111-2222-4333-8444-555555555555") ?? UUID()
  static let conversation = "0f1e2d3c-4b5a-4968-8776-655443322110"
  static var session: String {
    "supa-" + tab.uuidString.lowercased()
  }

  static func summary(
    _ id: String, agent: String = "claude", conversation: String? = Self.conversation, title: String = "SupaCode tab",
    cwd: String? = "/tmp"
  ) -> SessionSummary {
    SessionSummary(
      id: id, title: title, agent: agent, agentSessionID: conversation, source: "zmx", cwd: cwd,
      state: .idle, statusSource: .hook, updatedAt: Date(timeIntervalSince1970: 0)
    )
  }

  /// A worktree with a subfolder, and an opened SupaCode tab filed under it.
  @MainActor
  struct Tree {
    let root: URL
    let worktree: URL
    let subfolder: URL
    let shell: LocalShell

    init() throws {
      root = FileManager.default.temporaryDirectory.appending(path: "scc-" + UUID().uuidString)
      worktree = root.appending(path: "feat-import")
      subfolder = worktree.appending(path: "packages/host")
      try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
      shell = LocalShell(
        id: UUID(), folder: worktree.path, customTitle: "claude", supaCodeSession: SupaCodeContinueTests.session,
        supaCodeWorktree: worktree.path
      )
    }

    func remove() {
      try? FileManager.default.removeItem(at: root)
    }
  }

  @Test func theReportedConversationComesFromThatTabsOwnZmxSession() {
    let claude = SupaCodeConversation.reported(for: Self.session, in: [
      Self.summary("zmx:\(Self.session)~2", cwd: "/work/tree/packages/../packages/host"),
    ])
    #expect(claude == SupaCodeConversation(agent: .claude, id: Self.conversation, folder: "/work/tree/packages/host"))
    #expect(SupaCodeConversation.reported(for: Self.session, in: [
      Self.summary("zmx:\(Self.session)", cwd: "file://Mac.lan/work/tree"),
    ])?.folder == "/work/tree")
    #expect(claude?.resumeArguments == ["--resume", Self.conversation])
    let codex = SupaCodeConversation.reported(for: Self.session, in: [
      Self.summary("zmx:\(Self.session)", agent: "codex"),
    ])
    #expect(codex?.resumeArguments == ["resume", Self.conversation])
    // Another session whose name starts the same, OpenCode, a missing or malformed id, and a shell: nothing.
    for other in [
      Self.summary("zmx:\(Self.session)0~1"), Self.summary("zmx:\(Self.session)", agent: "opencode"),
      Self.summary("zmx:\(Self.session)", conversation: nil), Self.summary("zmx:\(Self.session)", conversation: "../x"),
      Self.summary("zmx:\(Self.session)", agent: "shell"),
    ] {
      #expect(SupaCodeConversation.reported(for: Self.session, in: [other]) == nil, "\(other.id) \(other.agent)")
    }
  }

  /// Continuing needs positive evidence that the agent stopped: the host lists the tab's own row and that row shows
  /// no agent. A missing row, a row still showing the agent, a copy elsewhere, a folder outside the worktree, no host
  /// and no installed agent all refuse.
  @MainActor
  @Test func continuingNeedsTheTabsRowWithoutTheAgentAndAFolderInsideTheWorktree() throws {
    let tree = try Tree()
    defer { tree.remove() }
    let conversation = SupaCodeConversation(agent: .claude, id: Self.conversation, folder: tree.subfolder.path)
    func refusal(
      _ sessions: [SessionSummary],
      _ conversation: SupaCodeConversation? = nil,
      host: Bool = true,
      installed: Bool = true
    ) -> String? {
      Workspace.continueRefusal(
        conversation ?? SupaCodeConversation(agent: .claude, id: Self.conversation, folder: tree.subfolder.path),
        shell: tree.shell, sessions: sessions, hostConnected: host, installed: installed
      )
    }
    let stopped = Self.summary("zmx:\(Self.session)~3", agent: "shell", conversation: nil)
    #expect(refusal([stopped]) == nil)
    #expect(refusal([stopped], host: false)?.contains("not connected") == true)
    #expect(refusal([])?.contains("does not list the tab") == true)
    #expect(refusal([Self.summary("zmx:\(Self.session)~3")])?.contains("still runs in this tab") == true)
    #expect(refusal([Self.summary("zmx:\(Self.session)~3", agent: "shell")])?
      .contains("still runs in this tab") == true)
    let elsewhere = Self.summary("tmux:work:%3", conversation: Self.conversation.uppercased(), title: "Other terminal")
    #expect(refusal([stopped, elsewhere])?.contains("\u{201C}Other terminal\u{201D}") == true)
    #expect(refusal([stopped, Self.summary("tmux:work:%4", conversation: UUID().uuidString)]) == nil)
    for folder in [tree.root.path, tree.worktree.appending(path: "gone").path, "/tmp", nil] {
      let outside = SupaCodeConversation(agent: .claude, id: Self.conversation, folder: folder)
      #expect(refusal([stopped], outside) == Workspace.folderRefusal, "\(folder ?? "nil")")
    }
    #expect(conversation.folder(inside: tree.worktree.path) == tree.subfolder.resolvingSymlinksInPath().path)
    #expect(refusal([stopped], installed: false)?.contains("not installed") == true)
  }

  /// The menu item reads the conversation from this Mac's live host, and the confirmation refuses while that host
  /// still reports it: the old tab's agent has not stopped. Nothing is started.
  @MainActor
  @Test func confirmingWhileTheOldTabStillRunsItStartsNothing() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let shell = LocalShell(
      id: UUID(), folder: root.path, customTitle: "claude", supaCodeSession: Self.session, supaCodeWorktree: root.path
    )
    try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")
    let server = SettingsServer(lookups: nil, undecided: false)
    server.sessions = [Self.summary("zmx:\(Self.session)~1", cwd: root.path)]
    let workspace = try Workspace(
      makeTransport: { _, _ in SettingsTransport(server: server) },
      records: OneRecord(endpoint: HostEndpoint(userInput: "http://127.0.0.1:47800")),
      local: LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    )
    await workspace.start(restoring: nil)
    workspace.openLocalTab(shell)
    let deadline = ContinuousClock.now + Readiness.deadline
    while workspace.continuableConversation == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let expected = SupaCodeConversation(agent: .claude, id: Self.conversation, folder: root.standardized.path)
    #expect(workspace.continuableConversation?.conversation == expected)
    workspace.beginContinuing()
    #expect(workspace.tabSheet == .continueConversation(shell.id, expected))
    workspace.confirmContinue()
    #expect(workspace.continueRefusal?.contains("still runs in this tab") == true)
    #expect(workspace.local?.sessions.map(\.id) == [shell.id])
  }

  @Test func geminiConversationsResumeWithAgyArgumentsAndAllowSiblingWorktreeFolder() throws {
    let gemini = SupaCodeConversation.reported(for: Self.session, in: [
      Self.summary("zmx:\(Self.session)", agent: "gemini", cwd: "/work/sibling-tree"),
    ])
    #expect(gemini == SupaCodeConversation(agent: .gemini, id: Self.conversation, folder: "/work/sibling-tree"))
    #expect(gemini?.resumeArguments == ["--resume", Self.conversation])
    #expect(QuickAgentProgram.execScript(
      for: "/Users/example/.local/bin/agy",
      arguments: ["--resume", Self.conversation]
    ) == "exec '/Users/example/.local/bin/agy' '--resume' '\(Self.conversation)'")
    #expect(QuickAgentProgram.execScript(for: "/Users/example/.local/bin/agy", arguments: ["bad\nid"]) == nil)

    let tree = try Tree()
    defer { tree.remove() }
    let sibling = tree.root.appending(path: "sibling-wt")
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
    var siblingShell = tree.shell
    siblingShell = LocalShell(
      id: UUID(), folder: sibling.path, customTitle: "agy",
      supaCodeSession: Self.session, supaCodeWorktree: tree.worktree.path
    )
    let conversation = SupaCodeConversation(agent: .gemini, id: Self.conversation, folder: sibling.path)
    #expect(conversation.folder(inside: siblingShell.supaCodeWorktree, fallback: siblingShell.folder)
      == sibling.resolvingSymlinksInPath().path)
    let stopped = Self.summary("zmx:\(Self.session)", agent: "shell", conversation: nil)
    #expect(Workspace.continueRefusal(
      conversation, shell: siblingShell, sessions: [stopped], hostConnected: true, installed: true
    ) == nil)
    let stillRunning = Self.summary("zmx:\(Self.session)", agent: "gemini", conversation: nil)
    #expect(Workspace.continueRefusal(
      conversation, shell: siblingShell, sessions: [stillRunning], hostConnected: true, installed: true
    )?.contains("still runs in this tab") == true)
  }

  /// After the user stopped the agent, the new terminal runs `claude --resume <id>` in the tab's folder, as its own
  /// zmx session; a conversation for another agent starts nothing.
  @MainActor
  @Test func theNewTerminalResumesTheConversationInTheSameFolder() async throws {
    let root = URL(fileURLWithPath: "/private/tmp/scc-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
    let sockets = root.appending(path: "s")
    let bin = root.appending(path: "bin")
    try FileManager.default.createDirectory(
      at: sockets,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let agent = bin.appending(path: "claude")
    try Data("#!/bin/sh\nprintf '%s|%s' \"$PWD\" \"$*\" > \"$HOME/args\"\nsleep 30\n".utf8).write(to: agent)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agent.path)
    let environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "ZMX_DIR": sockets.path, "SHELL": "/bin/sh"]
    let backend = try #require(LocalZmx.resolve(
      home: root, environment: environment, candidates: ZmxInstallation.candidates()
    ))
    let domain = "local.tamok.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: environment,
      zmxCandidates: [backend.executable],
      agentDirectories: [bin.path]
    )
    local.preferredBackend = .zmx
    await local.refresh()
    let program = try #require(LocalAgentProgram(.claude, directories: [bin.path]))
    let conversation = SupaCodeConversation(agent: .claude, id: Self.conversation)
    #expect(local.start(in: root.path, agent: program, resume: SupaCodeConversation(agent: .codex, id: "x")) == nil)
    let started = try #require(local.start(in: root.path, agent: program, resume: conversation))
    defer { _ = LocalCommand.read(backend.executable, ["kill", started.name], environment: environment) }
    #expect(started.name.hasPrefix("tamok-") && started.agent == .claude)
    let receipt = root.appending(path: "args")
    let deadline = ContinuousClock.now + Readiness.slowStep
    while !FileManager.default.fileExists(atPath: receipt.path), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    let recorded = try String(contentsOf: receipt, encoding: .utf8)
    #expect(recorded == root.path + "|--resume " + Self.conversation)
  }
}
