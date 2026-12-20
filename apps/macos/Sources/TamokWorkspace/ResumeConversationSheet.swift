import SwiftUI
import TamokClient
import TamokProtocol

/// Searchable sheet to browse and resume recent local conversations across Claude, Codex, Gemini, OpenCode, and Pi.
struct ResumeConversationSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  let workspace: Workspace

  @State private var conversations: [ResumableConversation] = []
  @State private var loading = true
  @State private var query = ""
  @State private var selectedAgent: ResumableAgent?
  @State private var currentFolderOnly = false
  @State private var errorMessage: String?

  private var activeFolder: String? {
    workspace.existingFolder.map(LocalRepositories.resolvedPath)
  }

  private var filtered: [ResumableConversation] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return conversations.filter { item in
      if let selectedAgent, item.agent != selectedAgent {
        return false
      }
      if currentFolderOnly, let activeFolder,
         LocalRepositories.resolvedPath(item.folder) != activeFolder
      {
        return false
      }
      if needle.isEmpty {
        return true
      }
      return item.title.lowercased().contains(needle)
        || item.folderName.lowercased().contains(needle)
        || item.agent.displayName.lowercased().contains(needle)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      filterBar
      if let errorMessage {
        Text(verbatim: errorMessage)
          .font(.caption)
          .foregroundStyle(.red)
      }
      listContent
    }
    .padding(20)
    .frame(width: 620, height: 480)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.resumeConversation.sheet")
    .task { await reload() }
  }

  private var header: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text("Resume Conversation").font(.title2.bold())
        Text("Continue a recent Claude Code, Codex, Gemini, OpenCode, or Pi session in a new terminal tab.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button("Done") { dismiss() }
        .keyboardShortcut(.cancelAction)
    }
  }

  private var filterBar: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        TextField("Search title, folder, or agent…", text: $query)
          .textFieldStyle(.roundedBorder)
          .accessibilityIdentifier("workspace.resumeConversation.search")
        if activeFolder != nil {
          Toggle("This folder", isOn: $currentFolderOnly)
            .toggleStyle(.checkbox)
            .controlSize(.small)
        }
        Button {
          Task { await reload() }
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(loading)
        .help("Refresh conversation list")
      }
      HStack(spacing: 6) {
        agentChip(title: "All", agent: nil)
        ForEach(ResumableAgent.allCases) { agent in
          agentChip(title: agent.displayName, agent: agent)
        }
      }
    }
  }

  private func agentChip(title: String, agent: ResumableAgent?) -> some View {
    let selected = selectedAgent == agent
    return Button(title) { selectedAgent = agent }
      .buttonStyle(.plain)
      .font(.caption.weight(selected ? .semibold : .regular))
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
      .background(
        selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06),
        in: Capsule()
      )
      .overlay(
        Capsule().strokeBorder(selected ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1)
      )
  }

  @ViewBuilder
  private var listContent: some View {
    if loading {
      VStack {
        Spacer()
        ProgressView("Scanning recent conversations…")
        Spacer()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if filtered.isEmpty {
      ContentUnavailableView(
        "No Matching Conversations",
        systemImage: "clock.arrow.circlepath",
        description: Text("Start a session with Claude, Codex, Gemini, OpenCode, or Pi and it will appear here.")
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      List(filtered) { item in
        conversationRow(item)
      }
      .listStyle(.inset)
    }
  }

  private func conversationRow(_ item: ResumableConversation) -> some View {
    HStack(spacing: 10) {
      agentMark(for: item.agent)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: item.title)
          .font(.callout.weight(.medium))
          .lineLimit(1)
        HStack(spacing: 6) {
          Text(verbatim: item.agent.displayName)
          Text("·")
          Text(verbatim: item.folderName)
          Text("·")
          Text(item.updatedAt, style: .relative)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
      }
      Spacer(minLength: 8)
      Button("Resume") { resume(item) }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
    .padding(.vertical, 2)
  }

  @ViewBuilder
  private func agentMark(for agent: ResumableAgent) -> some View {
    let installed = workspace.installedMark(agent.mark)
    if let image = installed ?? SidebarAgentMark.image(agent.mark, scheme: colorScheme) {
      Image(decorative: image, scale: 1)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: 18, height: 18)
        .clipShape(RoundedRectangle(cornerRadius: installed != nil ? 4 : 0, style: .continuous))
    } else {
      Image(systemName: "terminal")
        .frame(width: 18, height: 18)
        .foregroundStyle(.secondary)
    }
  }

  private func reload() async {
    loading = true
    errorMessage = nil
    let home = workspace.local?.home ?? FileManager.default.homeDirectoryForCurrentUser
    conversations = await ResumeConversationScanner(home: home).scan()
    loading = false
  }

  private func resume(_ item: ResumableConversation) {
    if let error = ResumeConversationLauncher.resume(item, in: workspace) {
      errorMessage = error
      return
    }
    errorMessage = nil
    dismiss()
  }

  static func resolveExecutable(named binary: String, directories: [String]) -> String? {
    ResumeConversationLauncher.resolveExecutable(named: binary, directories: directories)
  }
}

/// Shared explicit-action launcher for resuming a local conversation in an existing or new rosta terminal tab.
@MainActor
enum ResumeConversationLauncher {
  /// Resumes `item` in an existing open local tab if that conversation is already running, otherwise starts a new
  /// local terminal tab. Returns an error message on refusal or `nil` on success.
  static func resume(_ item: ResumableConversation, in workspace: Workspace) -> String? {
    if let existing = existingOpenShell(for: item, in: workspace) {
      workspace.openLocalTab(existing)
      return nil
    }
    guard let local = workspace.local, local.canStart else {
      return "Install rosta to start a terminal."
    }
    guard LocalRepositories.directoryExists(item.folder) else {
      return "The original folder \(item.folder) no longer exists."
    }
    guard let executable = resolveExecutable(named: item.agent.binaryName, directories: local.agentDirectories)
    else {
      return "\(item.agent.displayName) (\(item.agent.binaryName)) was not found in your PATH."
    }
    let args = item.agent.resumeArguments(for: item.conversationID)
    guard let script = QuickAgentProgram.execScript(for: executable, arguments: args) else {
      return "Could not build resume command for \(item.agent.displayName)."
    }
    guard let session = local.start(in: item.folder, script: script) else {
      return local.backendMessage ?? local.message ?? "Could not start terminal."
    }
    workspace.openLocalTab(session)
    return nil
  }

  /// Returns an open, non-ended local terminal tab already running `item.conversationID` for the same agent, so
  /// Resume focuses it instead of spawning a duplicate process on the same session ID.
  static func existingOpenShell(for item: ResumableConversation, in workspace: Workspace) -> LocalShell? {
    guard let local = workspace.local else { return nil }
    return matchingOpenShell(
      for: item,
      shells: local.sessions.filter { !local.hasEnded($0) && !local.agentUnavailable($0) },
      sessionForShell: { workspace.exactLoopbackSession(for: $0) }
    )
  }

  static func matchingOpenShell(
    for item: ResumableConversation,
    shells: [LocalShell],
    sessionForShell: (LocalShell) -> SessionSummary?
  ) -> LocalShell? {
    let targetID = item.conversationID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !targetID.isEmpty else { return nil }
    let targetMark = item.agent.mark
    for shell in shells {
      guard let session = sessionForShell(shell),
            let liveID = session.agentSessionID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            liveID == targetID,
            AgentIdentity(session: session).mark == targetMark
      else { continue }
      return shell
    }
    return nil
  }

  static func resolveExecutable(named binary: String, directories: [String]) -> String? {
    for directory in directories where directory.hasPrefix("/") {
      let path = URL(filePath: directory).appending(component: binary).path
      if QuickAgentProgram.isRegularExecutable(path) {
        return path
      }
    }
    return nil
  }
}

struct ResumeConversationSheetModifier: ViewModifier {
  @Bindable var workspace: Workspace

  func body(content: Content) -> some View {
    content.sheet(isPresented: $workspace.resumingConversation) {
      ResumeConversationSheet(workspace: workspace)
    }
  }
}
