import AppKit
import SwiftUI
import TamokClient

/// Resolves which actionable opt-in control the PR Inspector and Repo Activity popover show while GitHub lookups are
/// off.
enum PullRequestOptInAction: Equatable {
  /// A paired local host is connected; `settingsLoaded` indicates whether `hostSettings` has already arrived.
  case enableOnHost(hostID: String, settingsLoaded: Bool)
  /// No paired local host is required: Workspace turns on direct local GitHub CLI (`gh`) lookups itself.
  case enableLocally

  static func resolve(localHosts: [WorkspaceHost], hasBundledHelper _: Bool = false) -> Self {
    if let ready = localHosts.first(where: { $0.store.hostSettings != nil }) {
      return .enableOnHost(hostID: ready.id, settingsLoaded: true)
    }
    if let pending = localHosts.first {
      return .enableOnHost(hostID: pending.id, settingsLoaded: false)
    }
    return .enableLocally
  }

  var buttonTitle: String {
    "Turn On GitHub Lookups"
  }

  var accessibilityIdentifier: String {
    "inspector.pr.enableLookups"
  }
}

/// Reusable actionable hint when `gh` is missing or not authenticated.
struct GhAuthActionView: View {
  let workspace: Workspace
  let state: GhCLIAuthState
  @State private var copied = false

  private var canRunInTerminal: Bool {
    Self.canLaunchTerminal(state: state, canStartLocalTerminal: workspace.local?.canStart == true)
  }

  static func canLaunchTerminal(state: GhCLIAuthState, canStartLocalTerminal: Bool) -> Bool {
    state == .notAuthenticated && canStartLocalTerminal
  }

  static func copyButtonTitle(copied: Bool, showsTerminalLaunch: Bool) -> String {
    if copied {
      return "Copied"
    }
    return showsTerminalLaunch ? "Copy" : "Copy gh auth login"
  }

  private var title: String {
    state == .notInstalled ? "GitHub CLI (gh) Not Installed" : "GitHub CLI Not Signed In"
  }

  private var message: String {
    if state == .notInstalled {
      return "Install GitHub CLI (gh), then sign in to view pull requests, checks, and open issues."
    }
    if canRunInTerminal {
      return "Sign in with GitHub CLI (gh) in a Tamok terminal to view pull requests, checks, and open issues."
    }
    return "GitHub CLI (gh) is not signed in. Run gh auth login in a terminal."
  }

  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: "terminal").font(.title3).foregroundStyle(.secondary)
      Text(title).font(.subheadline.weight(.semibold))
      Text(message)
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        if canRunInTerminal {
          Button {
            launchAuthInTerminal()
          } label: {
            Label("Sign in in Terminal", systemImage: "terminal")
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .help("Open a Tamok terminal tab running gh auth login")
          .accessibilityIdentifier("workspace.github.runAuthLogin")
        }

        Button(Self.copyButtonTitle(copied: copied, showsTerminalLaunch: canRunInTerminal)) {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("gh auth login", forType: .string)
          copied = true
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Copy gh auth login to the clipboard")
        .accessibilityIdentifier("workspace.github.copyAuthLogin")
      }
    }
    .frame(maxWidth: .infinity)
    .padding(12)
  }

  private func launchAuthInTerminal() {
    guard let local = workspace.local, local.canStart else { return }
    let folder = workspace.folderContext.flatMap { LocalRepositories.directoryExists($0) ? $0 : nil }
      ?? (LocalRepositories.directoryExists(local.folder) ? local.folder : local.home.path)
    guard let shell = local.start(in: folder, script: "gh auth login") else { return }
    workspace.openLocalTab(shell)
  }
}

/// Actionable opt-in prompt for `PullRequestInspectorView` across all local-host states (TAM-262).
struct PullRequestOptInPrompt: View {
  let workspace: Workspace
  let context: SelectedWorktreeContext?
  let canLookUp: Bool
  @State private var busy = false
  @State private var authState: GhCLIAuthState?

  private var action: PullRequestOptInAction {
    PullRequestOptInAction.resolve(
      localHosts: workspace.localHosts,
      hasBundledHelper: BundledHostInstallation.current != nil
    )
  }

  var body: some View {
    let resolved = action
    VStack(alignment: .leading, spacing: 12) {
      Label("GitHub Lookups Are Off", systemImage: "hand.raised")
        .font(.subheadline.weight(.semibold))
      Text("Turn on GitHub lookups to inspect pull requests, checks, and open issues using your local GitHub CLI (gh).")
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Button(resolved.buttonTitle) {
          perform(resolved)
        }
        .buttonStyle(.borderedProminent)
        .disabled(busy)
        .accessibilityIdentifier(resolved.accessibilityIdentifier)
        if busy {
          ProgressView().controlSize(.small)
        }
      }
      if !canLookUp {
        GhAuthActionView(workspace: workspace, state: .notInstalled)
      } else if let authState, authState != .available {
        GhAuthActionView(workspace: workspace, state: authState)
      }
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(16)
    .accessibilityIdentifier("inspector.pr.optInOff")
  }

  private func perform(_ action: PullRequestOptInAction) {
    Task {
      busy = true
      defer { busy = false }
      if case let .enableOnHost(hostID, settingsLoaded) = action, !settingsLoaded,
         let host = workspace.localHosts.first(where: { $0.id == hostID }) ?? workspace.localHosts.first
      {
        try? await host.connection?.readSettings()
      }
      await workspace.setLocalGitHubLookups(true)
      authState = canLookUp ? await GhAuthChecker.check() : .notInstalled
      await reloadSelectedBranch()
    }
  }

  private func reloadSelectedBranch() async {
    guard workspace.pullRequestOptIn == .on, let repo = context?.repository, let branch = context?.branch else {
      return
    }
    await workspace.inspector.pullRequestDetails.load(repository: repo, branch: branch, optIn: .on, force: true)
  }
}
