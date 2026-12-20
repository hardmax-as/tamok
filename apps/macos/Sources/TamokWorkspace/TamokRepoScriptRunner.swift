import SwiftUI

/// Lifecycle or named script action sourced from a repository's `tamok.json`.
nonisolated enum TamokRepoScriptKind: Equatable, Sendable {
  case setup
  case run
  case archive
  case named(String)

  var title: String {
    switch self {
    case .setup: "Setup"
    case .run: "Run"
    case .archive: "Archive"
    case let .named(name): name
    }
  }
}

/// Pending explicit trust approval request before running a script from an unapproved or modified `tamok.json`.
struct TamokRepoScriptApproval: Identifiable, Equatable {
  let id = UUID()
  let loaded: LoadedTamokRepoConfig
  let worktreePath: String
  let kind: TamokRepoScriptKind
  let command: String
}

/// Runs explicitly approved `tamok.json` scripts in managed local terminals and tracks `⌘R` / `⌘.` run tabs.
@MainActor
@Observable
final class TamokRepoScriptRunner {
  let trustStore: TamokRepoTrustStore
  var pendingApproval: TamokRepoScriptApproval?
  /// Maps normalized worktree path → active `Run` (`⌘R`) terminal shell ID for `⌘.` Stop.
  private(set) var activeRunShells: [String: UUID] = [:]

  init(defaults: UserDefaults = .standard) {
    trustStore = TamokRepoTrustStore(defaults: defaults)
  }

  func loadedConfig(for repoRoot: String) -> LoadedTamokRepoConfig? {
    LoadedTamokRepoConfig.load(repoRoot: repoRoot)
  }

  func activeRunShellID(in worktreePath: String) -> UUID? {
    activeRunShells[LocalWorkspace.normalizedSidebarPath(worktreePath)]
  }

  func canStopRun(in worktreePath: String, workspace: Workspace) -> Bool {
    guard let shellID = activeRunShellID(in: worktreePath),
          let local = workspace.local,
          let shell = local.sessions.first(where: { $0.id == shellID })
    else { return false }
    return !local.hasEnded(shell) && local.attachment(for: shellID)?.hasActiveTransport == true
  }

  /// Requests execution of a `tamok.json` script. Runs immediately only if the file's exact SHA-256 is
  /// already trusted; otherwise presents the explicit trust approval sheet.
  @discardableResult
  func request(
    _ kind: TamokRepoScriptKind,
    in worktreePath: String,
    repoRoot: String,
    workspace: Workspace
  ) -> Bool {
    guard let loaded = LoadedTamokRepoConfig.load(repoRoot: repoRoot),
          let command = command(for: kind, in: loaded.config)
    else { return false }
    if trustStore.isTrusted(loaded) {
      execute(kind: kind, command: command, in: worktreePath, workspace: workspace)
      return true
    }
    pendingApproval = TamokRepoScriptApproval(
      loaded: loaded,
      worktreePath: worktreePath,
      kind: kind,
      command: command
    )
    return false
  }

  /// Explicit user confirmation from `TamokRepoTrustSheet`: records the SHA-256 approval and runs the script.
  func approveAndRun(_ approval: TamokRepoScriptApproval, in workspace: Workspace) {
    trustStore.approve(approval.loaded)
    pendingApproval = nil
    execute(kind: approval.kind, command: approval.command, in: approval.worktreePath, workspace: workspace)
  }

  func cancelApproval() {
    pendingApproval = nil
  }

  /// Explicit user `⌘.` Stop action: sends Ctrl-C (`0x03`) to the tracked `Run` terminal for `worktreePath`.
  @discardableResult
  func stopRun(in worktreePath: String, workspace: Workspace) -> Bool {
    let key = LocalWorkspace.normalizedSidebarPath(worktreePath)
    guard let shellID = activeRunShells[key],
          let terminal = workspace.local?.attachment(for: shellID),
          terminal.hasActiveTransport
    else { return false }
    terminal.sendTransportBytes([0x03])
    return true
  }

  private func command(for kind: TamokRepoScriptKind, in config: TamokRepoConfig) -> String? {
    switch kind {
    case .setup: config.cleaned(config.setup)
    case .run: config.cleaned(config.run)
    case .archive: config.cleaned(config.archive)
    case let .named(name): config.namedScripts.first { $0.name == name }?.command
    }
  }

  private func execute(
    kind: TamokRepoScriptKind,
    command: String,
    in worktreePath: String,
    workspace: Workspace
  ) {
    guard let local = workspace.local, local.canStart else { return }
    let key = LocalWorkspace.normalizedSidebarPath(worktreePath)
    if let shell = local.start(in: worktreePath, script: command) {
      local.rename(shell.id, to: kind.title)
      workspace.openLocalTab(shell)
      if kind == .run {
        activeRunShells[key] = shell.id
      }
    }
  }
}

/// Explicit trust gate presented before executing scripts from an unapproved or modified `tamok.json`.
struct TamokRepoTrustSheet: View {
  let approval: TamokRepoScriptApproval
  let onApprove: () -> Void
  let onCancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        Image(systemName: "checkmark.shield")
          .font(.title2)
          .foregroundStyle(WorkspaceChrome.selection)
        VStack(alignment: .leading, spacing: 2) {
          Text("Approve Repository Script?")
            .font(.headline)
          Text(verbatim: URL(filePath: approval.loaded.repoRoot).lastPathComponent)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      Text(
        "This repository defines a \(approval.kind.title) command in tamok.json. "
          + "Review the exact command below before approving. Trust automatically resets if tamok.json changes."
      )
      .font(.callout)
      .foregroundStyle(.secondary)

      VStack(alignment: .leading, spacing: 6) {
        Text(verbatim: "\(approval.kind.title) command")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Text(verbatim: approval.command)
          .font(.system(.callout, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(10)
          .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
      }

      HStack(spacing: 6) {
        Text("SHA-256:")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
        Text(verbatim: approval.loaded.shortFingerprint)
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
        Spacer()
      }

      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: onCancel)
          .keyboardShortcut(.cancelAction)
        Button("Trust & Run", action: onApprove)
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("tamokRepoConfig.approveRun")
      }
    }
    .padding(20)
    .frame(width: 480)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tamokRepoConfig.trustSheet")
  }
}

struct TamokRepoTrustSheetModifier: ViewModifier {
  let workspace: Workspace

  func body(content: Content) -> some View {
    content.sheet(
      item: Binding(
        get: { workspace.repoScripts.pendingApproval },
        set: {
          if $0 == nil {
            workspace.repoScripts.cancelApproval()
          }
        }
      )
    ) { approval in
      TamokRepoTrustSheet(
        approval: approval,
        onApprove: { workspace.repoScripts.approveAndRun(approval, in: workspace) },
        onCancel: { workspace.repoScripts.cancelApproval() }
      )
    }
  }
}
