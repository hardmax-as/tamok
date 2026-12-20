import Darwin
import Foundation
import TamokProtocol

private struct FileIdentity: Equatable {
  let device: dev_t
  let inode: ino_t

  init?(_ path: String) {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    device = info.st_dev
    inode = info.st_ino
  }
}

struct LocalAgentProgram: Identifiable {
  let agent: StartAgent
  let executable: String
  private let identity: FileIdentity
  var id: StartAgent {
    agent
  }

  var isAvailable: Bool {
    Self.executableFile(executable) && FileIdentity(executable) == identity
  }

  init?(_ agent: StartAgent, directories: [String]) {
    for directory in directories where directory.hasPrefix("/") {
      let path = URL(filePath: directory).appending(component: agent.rawValue).path
      if Self.executableFile(path), let identity = FileIdentity(path) {
        self.agent = agent
        executable = path
        self.identity = identity
        return
      }
    }
    return nil
  }

  private static func executableFile(_ path: String) -> Bool {
    var info = stat()
    return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
      && FileManager.default.isExecutableFile(atPath: path)
  }

  static func directories(home: URL, path: String?) -> [String] {
    let inherited = (path ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
    let user = [".local/bin", ".opencode/bin", ".bun/bin", ".cargo/bin", ".nix-profile/bin"]
    return inherited + user.map { home.appending(path: $0).path }
      + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/run/current-system/sw/bin", "/usr/bin", "/bin"]
  }
}

/// A sheet snapshots its checkout and executable choices. Opening it never executes a candidate.
@Observable
final class LocalAgentDraft: Identifiable {
  let folder: String
  let programs: [LocalAgentProgram]
  var choice: StartAgent?
  var accountProfileID: UUID?
  private let accountStore: AgentAccountStore
  private let checkout: FileIdentity?
  private(set) var finished = false
  private(set) var message: String?

  init(local: LocalWorkspace, accountStore: AgentAccountStore = .shared) {
    folder = local.folder
    self.accountStore = accountStore
    checkout = FileIdentity(folder + "/.git")
    programs = StartAgent.allCases.compactMap { LocalAgentProgram($0, directories: local.agentDirectories) }
    choice = programs.first?.agent
    accountProfileID = choice
      .flatMap(AgentAccountProvider.init(startAgent:))
      .flatMap { accountStore.selectedProfile(for: $0)?.id }
  }

  var availableAccounts: [AgentAccountProfile] {
    guard let choice, let provider = AgentAccountProvider(startAgent: choice) else { return [] }
    return accountStore.profiles(for: provider)
  }

  var program: LocalAgentProgram? {
    programs.first { $0.agent == choice }
  }

  func cancel() {
    finished = true
  }

  @discardableResult
  func confirm(in workspace: Workspace) -> Bool {
    guard !finished, let local = workspace.local, let program else { return false }
    guard local.selectedRepository != nil, local.folder == folder, let checkout,
          FileIdentity(folder + "/.git") == checkout
    else {
      message = "This worktree is unavailable. Cancel, refresh This Mac and select the worktree again."
      return false
    }
    guard program.isAvailable else {
      message = "This executable changed or is unavailable. Restore the installation and reopen New Agent."
      return false
    }
    let selectedAccount = availableAccounts.first { $0.id == accountProfileID }
    let session: LocalShell? = if let selectedAccount,
                                  let script = AgentAccountStore.scopedLaunchScript(
                                    executablePath: program.executable,
                                    profile: selectedAccount
                                  )
    {
      local.start(in: folder, script: script)
    } else {
      local.start(in: folder, agent: program)
    }
    guard let session else {
      message = local.backendMessage ?? local.message ?? "Refresh This Mac and try again."
      return false
    }
    finished = true
    workspace.openLocalTab(session)
    return true
  }
}
