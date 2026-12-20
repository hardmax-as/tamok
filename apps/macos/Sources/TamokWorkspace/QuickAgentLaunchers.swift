import AppKit
import Darwin
import Foundation
import Observation
import SwiftUI
import TamokClient
import TamokProtocol

/// One discovered, executable coding-agent CLI binary in the user's configured agent directories.
nonisolated struct QuickAgentProgram: Identifiable, Equatable, Sendable {
  struct Identity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init?(_ path: String) {
      var info = stat()
      guard stat(path, &info) == 0 else { return nil }
      device = info.st_dev
      inode = info.st_ino
    }
  }

  let kind: QuickAgentKind
  let executable: String
  private let identity: Identity

  var id: QuickAgentKind {
    kind
  }

  var isAvailable: Bool {
    Self.isRegularExecutable(executable) && Identity(executable) == identity
  }

  init?(_ kind: QuickAgentKind, directories: [String]) {
    for directory in directories where directory.hasPrefix("/") {
      let path = URL(filePath: directory).appending(component: kind.binaryName).path
      if Self.isRegularExecutable(path), let identity = Identity(path) {
        self.kind = kind
        executable = path
        self.identity = identity
        return
      }
    }
    return nil
  }

  static func isRegularExecutable(_ path: String) -> Bool {
    var info = stat()
    return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
      && FileManager.default.isExecutableFile(atPath: path)
  }

  /// POSIX-safe `exec` script for agents without a `StartAgent` enum case (such as `agy`).
  static func execScript(for executablePath: String, arguments: [String] = []) -> String? {
    guard executablePath.hasPrefix("/"), !executablePath.contains("\u{0}") else { return nil }
    let escapedPath = executablePath.replacingOccurrences(of: "'", with: "'\\''")
    var parts = ["exec '\(escapedPath)'"]
    for argument in arguments {
      guard !argument.contains("\u{0}"), !argument.contains("\n"), !argument.contains("\r") else { return nil }
      let escapedArg = argument.replacingOccurrences(of: "'", with: "'\\''")
      parts.append("'\(escapedArg)'")
    }
    return parts.joined(separator: " ")
  }
}

/// Off-main-actor discovery of installed quick-launch coding agents. Never executes any candidate.
nonisolated enum QuickAgentDiscovery {
  @concurrent static func discover(directories: [String]) async -> [QuickAgentProgram] {
    QuickAgentKind.allCases.compactMap { QuickAgentProgram($0, directories: directories) }
  }
}

/// Cached list of installed coding agents for the top-bar Quick Agent Launcher strip.
@Observable
final class QuickAgentCatalog {
  static let shared = QuickAgentCatalog()

  private(set) var installed: [QuickAgentProgram] = []
  @ObservationIgnored private var scannedDirectories: [String]?

  func load(directories: [String], force: Bool = false) async {
    guard force || scannedDirectories != directories else { return }
    scannedDirectories = directories
    let found = await QuickAgentDiscovery.discover(directories: directories)
    if scannedDirectories == directories {
      installed = found
    }
  }

  func visiblePrograms(settings: ToolbarCustomizationSettings) -> [QuickAgentProgram] {
    installed.filter { settings.isAgentVisible($0.kind) }
  }
}

/// Explicit-action launcher wiring Quick Agent clicks to Workspace's active terminal backend (Tamok Rosta / zmx).
struct QuickAgentLauncher {
  enum LaunchResult: Equatable {
    case launchedAgent(StartAgent, folder: String)
    case launchedScript(QuickAgentKind, script: String, folder: String)
    case unavailable(reason: String)
  }

  typealias AgentStarter = @MainActor (Workspace, LocalWorkspace, LocalAgentProgram, String) -> Bool
  typealias ScriptStarter = @MainActor (Workspace, String, String) -> Bool

  var startAgent: AgentStarter
  var startScript: ScriptStarter
  var accountStore: AgentAccountStore

  init(
    startAgent: @escaping AgentStarter = { workspace, local, program, folder in
      guard let session = local.start(in: folder, agent: program) else { return false }
      workspace.openLocalTab(session)
      return true
    },
    startScript: @escaping ScriptStarter = { workspace, script, folder in
      guard let session = workspace.local?.start(in: folder, script: script) else { return false }
      workspace.openLocalTab(session)
      return true
    },
    accountStore: AgentAccountStore = .shared
  ) {
    self.startAgent = startAgent
    self.startScript = startScript
    self.accountStore = accountStore
  }

  func canLaunch(in workspace: Workspace) -> Bool {
    guard let local = workspace.local, local.ready, local.canStart,
          let folder = workspace.folderContext, LocalRepositories.directoryExists(folder)
    else { return false }
    return true
  }

  /// Starts one agent terminal strictly in response to an explicit user click or shortcut.
  @discardableResult
  func launch(_ program: QuickAgentProgram, in workspace: Workspace) -> LaunchResult {
    guard let local = workspace.local, local.ready, local.canStart else {
      return .unavailable(reason: "Install rosta to start terminals.")
    }
    guard let folder = workspace.folderContext, LocalRepositories.directoryExists(folder) else {
      return .unavailable(reason: "Select a folder or worktree first.")
    }
    guard program.isAvailable else {
      return .unavailable(reason: "\(program.kind.displayName) executable is no longer available.")
    }
    if let provider = AgentAccountProvider(quickAgent: program.kind),
       let scoped = accountStore.scopedLaunchScript(executablePath: program.executable, provider: provider)
    {
      guard startScript(workspace, scoped, folder) else {
        return .unavailable(reason: local.backendMessage ?? local.message ?? "Could not start terminal.")
      }
      return .launchedScript(program.kind, script: scoped, folder: folder)
    }
    if let startAgentKind = program.kind.startAgent {
      guard let resolved = LocalAgentProgram(startAgentKind, directories: local.agentDirectories),
            resolved.isAvailable
      else {
        return .unavailable(reason: "\(program.kind.displayName) executable is unavailable.")
      }
      guard startAgent(workspace, local, resolved, folder) else {
        return .unavailable(reason: local.backendMessage ?? local.message ?? "Could not start terminal.")
      }
      return .launchedAgent(startAgentKind, folder: folder)
    }
    guard let script = QuickAgentProgram.execScript(for: program.executable) else {
      return .unavailable(reason: "Invalid executable path for \(program.kind.displayName).")
    }
    guard startScript(workspace, script, folder) else {
      return .unavailable(reason: local.backendMessage ?? local.message ?? "Could not start terminal.")
    }
    return .launchedScript(program.kind, script: script, folder: folder)
  }

  static func tooltip(for kind: QuickAgentKind, folder: String?, canStartBackend: Bool) -> String {
    guard canStartBackend else {
      return "Install rosta or zmx to start \(kind.displayName)"
    }
    guard let folder, LocalRepositories.directoryExists(folder) else {
      return "Select a folder to start \(kind.displayName)"
    }
    let name = URL(fileURLWithPath: folder).lastPathComponent
    return "New \(kind.displayName) terminal in \(name) (\(kind.shortcutLabel))"
  }
}

/// Top-bar strip of compact Quick Agent Launcher icon buttons (Claude Code, Codex, Gemini, OpenCode, Pi).
struct FocusedQuickAgentLaunchers: View {
  let workspace: Workspace
  var catalog: QuickAgentCatalog = .shared
  var settings: ToolbarCustomizationSettings = .shared
  var launcher = QuickAgentLauncher()

  @Environment(\.colorScheme) private var colorScheme
  @State private var hovered: QuickAgentKind?

  var body: some View {
    if settings.showQuickAgentLaunchers, let local = workspace.local {
      let programs = catalog.visiblePrograms(settings: settings)
      let enabled = launcher.canLaunch(in: workspace)
      let folder = workspace.folderContext
      let canStartBackend = local.ready && local.canStart

      HStack(spacing: 3) {
        ForEach(programs) { program in
          agentButton(
            program: program,
            enabled: enabled,
            folder: folder,
            canStartBackend: canStartBackend
          )
        }
      }
      .padding(.horizontal, programs.isEmpty ? 0 : 6)
      .frame(width: programs.isEmpty ? 0 : nil, height: 28)
      .fixedSize()
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("workspace.topbar.quickAgents")
      .task(id: local.agentDirectories) {
        await catalog.load(directories: local.agentDirectories)
      }
    }
  }

  private func agentButton(
    program: QuickAgentProgram,
    enabled: Bool,
    folder: String?,
    canStartBackend: Bool
  ) -> some View {
    let kind = program.kind
    let tip = QuickAgentLauncher.tooltip(for: kind, folder: folder, canStartBackend: canStartBackend)
    let isHovered = hovered == kind && enabled
    return Button {
      launcher.launch(program, in: workspace)
    } label: {
      agentMarkView(for: kind)
        .frame(width: 28, height: 24)
        .background(isHovered ? Color.primary.opacity(0.12) : Color.clear, in: Capsule())
        .contentShape(Capsule())
        .opacity(enabled ? 1 : 0.4)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .keyboardShortcut(KeyEquivalent(kind.shortcutDigit), modifiers: [.command, .option])
    .onHover { hovering in
      if hovering {
        hovered = kind
      } else if hovered == kind {
        hovered = nil
      }
    }
    .help(tip)
    .accessibilityLabel(tip)
    .accessibilityIdentifier("workspace.topbar.quickAgent.\(kind.rawValue)")
  }

  @ViewBuilder
  private func agentMarkView(for kind: QuickAgentKind) -> some View {
    let installed = workspace.installedMark(kind.mark)
    if let image = installed ?? SidebarAgentMark.image(kind.mark, scheme: colorScheme) {
      Image(decorative: image, scale: 1)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: 15, height: 15)
        .clipShape(RoundedRectangle(cornerRadius: installed != nil ? 3.5 : 0, style: .continuous))
        .accessibilityHidden(true)
    } else {
      Image(systemName: "terminal")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
  }
}
