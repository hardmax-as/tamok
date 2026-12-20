import AppKit
import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalTerminalTests {
  struct Setup {
    let root: URL
    let repo: URL
    let tree: URL
    let sockets: URL
    let domain = UUID().uuidString
    let defaults: UserDefaults
    var env: [String: String] {
      [
        "HOME": root.path,
        "PATH": "/usr/bin:/bin",
        "SHELL": "/bin/bash",
        "ZMX_DIR": sockets.path,
        "TAMOK_DATA_DIR": root.path,
        "HISTFILE": "/dev/null",
      ]
    }

    init() throws {
      root = URL(fileURLWithPath: "/private/tmp/t107-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
      repo = root.appending(path: "development/test repo")
      tree = root.appending(path: "linked tree")
      sockets = root.appending(path: "sockets")
      defaults = try #require(UserDefaults(suiteName: domain))
      try FileManager.default.createDirectory(
        at: root,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
      )
      try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: false)
    }

    var standalone: String {
      root.appending(path: ".local/bin/zmx").path
    }

    func prepareShellFixture() throws {
      let source = try #require(LocalTerminalTests.installedZmx)
      let target = URL(filePath: standalone)
      try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: URL(filePath: source.executable).resolvingSymlinksInPath(), to: target)
      try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
      let bin = root.appending(path: "bin")
      try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
      try FileManager.default.createSymbolicLink(
        at: bin.appending(path: "test-cli"),
        withDestinationURL: URL(fileURLWithPath: "/usr/bin/true")
      )
      try Data("export PATH=\"$HOME/bin:$PATH\"\n".utf8).write(to: root.appending(path: ".bash_profile"))
      for args in [
        ["init", "-b", "main"],
        [
          "-c",
          "user.name=Fixture",
          "-c",
          "user.email=test@example.invalid",
          "-c",
          "commit.gpgSign=false",
          "commit",
          "--allow-empty",
          "-m",
          "fixture",
        ],
        ["worktree", "add", "-b", "linked", tree.path],
      ] {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-c", "core.hooksPath=/dev/null", "-C", repo.path] + args
        git.environment = env
        git.standardInput = FileHandle.nullDevice
        git.standardOutput = FileHandle.nullDevice
        try git.run()
        git.waitUntilExit()
        try #require(git.terminationStatus == 0, "git \(args) failed")
      }
    }

    func workspace() -> Workspace {
      let local = LocalWorkspace(
        defaults: defaults,
        home: root,
        environment: env,
        loginShell: "/bin/bash",
        zmxCandidates: ZmxInstallation.candidates(home: root).filter { $0 != ZmxInstallation.bundled }
      )
      local.preferredBackend = .zmx
      return Workspace(defaults: defaults, local: local)
    }

    func remove() {
      ZmxTestCleanup.terminateAll(sockets: sockets, environment: env, root: root, zmxExecutable: standalone)
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    func list() -> String {
      LocalCommand.read(standalone, ["ls"], environment: env)
        .flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    }
  }

  private nonisolated static var installedZmx: ZmxInstallation? {
    LocalZmx.resolve(
      home: FileManager.default.homeDirectoryForCurrentUser,
      environment: ProcessInfo.processInfo.environment
    )
  }

  @Test(.enabled(if: installedZmx != nil))
  func localShellSurvivesWorkspaceReopen() async throws {
    try await exercise(phoneHost: nil)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_LOCAL_ZMX_HOST"] != nil))
  func alreadyPairedReaderObservesTheNewTerminal() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_LOCAL_ZMX_HOST"])
    let host = try DisposableHost(binary: URL(fileURLWithPath: path), name: "Local fixture")
    defer { try? host.remove() }
    try await exercise(phoneHost: host)
  }

  @Test(.enabled(if: installedZmx != nil))
  func closingLocalTabsReleasesEachViewerAndDetachesItsProcess() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    try setup.prepareShellFixture()
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    await workspace.start(restoring: nil)
    await local.refresh()
    workspace.chooseFolder(setup.tree.path)

    for _ in 0 ..< 6 {
      workspace.newTerminal()
      let shell = try #require(workspace.localShell(workspace.selection))
      defer { _ = LocalCommand.read(setup.standalone, ["kill", "--force", shell.name], environment: setup.env) }
      await local.finishStartingTerminals()
      try await waitFor("one attached viewer") { setup.list().contains("clients=1") }
      weak var viewer = local.attachment(for: shell.id)
      try #require(viewer != nil)
      workspace.layout.close()
      try await waitFor("closed tab released its view and detached from its surviving shell") {
        viewer == nil && local.attachment(for: shell.id) == nil && setup.list().contains("clients=0")
      }
    }
  }

  /// A real Codex TUI talking only to a loopback provider, in a private home with no paired host.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_CODEX_SIGNALS"] != nil))
  func localCodexReportsWorkAndAQuestionWithoutAHost() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    try setup.prepareShellFixture()
    let binary = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_CODEX_SIGNALS"])
    let bin = setup.root.appending(path: "bin")
    try FileManager.default.createSymbolicLink(
      at: bin.appending(path: "codex"), withDestinationURL: URL(filePath: binary)
    )
    let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Fixtures/codex-question.py")
    try FileManager.default.copyItem(at: fixture, to: bin.appending(path: "codex-question.py"))
    let config = setup.root.appending(path: ".codex")
    try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
    try Data("[projects.\"\(setup.repo.path)\"]\ntrust_level=\"trusted\"\n".utf8)
      .write(to: config.appending(path: "config.toml"))
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    await local.refresh()
    workspace.chooseFolder(setup.repo.path)
    workspace.newTerminal(script: #"exec /usr/bin/python3 "$HOME/bin/codex-question.py""#)
    let shell = try #require(local.sessions.first)
    defer {
      local.detach()
      _ = LocalCommand.read(setup.standalone, ["kill", "--force", shell.name], environment: setup.env)
    }
    let pane = try #require(workspace.layout.focused)
    try await waitFor("Codex working in the tab") { workspace.sessionState(for: pane) == .working }
    try Data().write(to: setup.root.appending(path: "observed-working"))
    try await waitFor("Codex question in the tab") { workspace.sessionState(for: pane) == .needsYou(reason: .question) }
    #expect(local.attachment(for: shell.id)?.signals.state == .needsYou(reason: .question))
  }

  private func exercise(phoneHost: DisposableHost?) async throws {
    let setup = try Setup()
    defer { setup.remove() }
    try setup.prepareShellFixture()
    let phone = HostStore()
    var connection: HostConnection?
    if let host = phoneHost {
      try await host.start(zmx: setup.sockets)
      connection = try await host.pairedReader(phone)
      try await waitFor("paired before launch") { phone.connection.isLive }
    }

    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    await workspace.start(restoring: nil)
    await local.refresh()
    #expect(local.backend?.executable == setup.standalone)
    let repo = try #require(local.repos.first { $0.id == setup.repo.path })
    #expect(repo.worktrees?.map(\.path) == [setup.repo.path, setup.tree.path])
    workspace.chooseFolder(setup.tree.path)
    #expect(local.sessions.isEmpty && local.terminal == nil && !setup.list().contains("pid="))

    workspace.newTerminal()
    let shell = try #require(local.sessions.first)
    defer {
      local.detach()
      _ = LocalCommand.read(setup.standalone, ["kill", "--force", shell.name], environment: setup.env)
    }
    try await waitFor("new zmx socket") { local.sessions.first?.socket != nil }
    let terminal = try #require(local.terminal)
    try await checkSignals(workspace, shell: shell, terminal: terminal, setup: setup)
    let window = try focus(terminal)
    defer { window.contentView = nil }
    let first = try await checkShell(terminal, setup: setup)
    if let connection {
      let prefix = "zmx:" + shell.name + "~"
      try await waitFor("phone discovery") { phone.sessions.keys.contains { $0.hasPrefix(prefix) } }
      let id = try #require(phone.sessions.keys.first { $0.hasPrefix(prefix) })
      await connection.subscribe(sessionId: id)
      try await waitFor("phone screen") { phone.screens[id]?.vt.contains("LOCAL-PTY-READY") == true }
      #expect(try phoneHost?.pairedIDs().count == 1)
    }
    try await checkMouseReport(terminal, window: window, folder: setup.tree)
    try await startInputWitness(terminal, in: setup.tree)
    try await writeQueriesWhileDetached(local, setup: setup)
    workspace.hideReaders()
    try await checkReopen(setup, shell: shell, first: first)
    await connection?.stop()
    if let phoneHost {
      let audit = phoneHost.directory.appending(path: "audit.jsonl")
      #expect(!FileManager.default.fileExists(atPath: audit.path) || (try? Data(contentsOf: audit))?.isEmpty == true)
    }
  }
}

extension LocalTerminalTests {
  private func checkShell(_ terminal: LocalTerminal, setup: Setup) async throws -> String {
    let proof = setup.tree.appending(path: "proof")
    // Publish each PID and directory together for the polling test process.
    let command = "command -v test-cli > cli; tty > terminal-device; stty size > dimensions; " +
      "printf '%s\\n' \"$$\" \"$PWD\" > proof.tmp && mv proof.tmp proof; echo LOCAL-PTY-READY\r"
    terminal.insertText(command)
    try await waitFor("key input in chosen worktree") { FileManager.default.fileExists(atPath: proof.path) }
    let cli = try String(contentsOf: setup.tree.appending(path: "cli"), encoding: .utf8)
    #expect(cli.trimmingCharacters(in: .newlines) == setup.root.appending(path: "bin/test-cli").path)
    let first = try String(contentsOf: proof, encoding: .utf8)
    let fields = first.split(separator: "\n")
    try #require(fields.count == 2 && String(fields.last ?? "") == setup.tree.path)
    return first
  }

  private func focus(_ terminal: LocalTerminal) throws -> FixtureKeyboardWindow {
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    window.contentView = terminal
    try #require(window.makeFirstResponder(terminal))
    return window
  }

  private func startInputWitness(_ terminal: LocalTerminal, in folder: URL) async throws {
    // Once no viewer is attached, the shell writes queries. Any reply would land in the line it then reads. Not
    // device attributes: zmx answers those itself while no viewer is attached (docs/versions).
    terminal.insertText(
      "stty -icanon -echo; echo INPUT-WITNESS; touch input-ready; " +
        "while [ ! -e detached ]; do sleep 0.05; done; " +
        #"printf '\033[6n\033[5n\033]11;?\033\\'; echo QUERIES-WHILE-DETACHED; touch queries-written; "# +
        "IFS= read -r line; printf %s \"$line\" > input-witness; stty sane; touch input-done\r"
    )
    try await waitFor("raw input witness") {
      FileManager.default.fileExists(atPath: folder.appending(path: "input-ready").path)
    }
  }

  private func checkReopen(_ setup: Setup, shell: LocalShell, first: String) async throws {
    let reopened = setup.workspace()
    await reopened.start(restoring: nil)
    let again = try #require(reopened.local)
    defer { again.detach() }
    // Restoring the tabs alone leaves the PTY alone. The viewer attaches once zmx is found.
    let restored = try #require(reopened.localShell(reopened.selection))
    #expect(restored.id == shell.id && again.terminal == nil)
    let pid = try #require(first.split(separator: "\n").first)
    #expect(setup.list().contains("pid=" + pid))
    try checkDimensions(setup)
    await again.refresh()
    // The restored tab reattaches without Resume Terminal, and types nothing into the shell.
    let resumed = try #require(again.terminal)
    #expect(again.activeID == restored.id && again.attachment(for: restored.id) === resumed)
    let window = try focus(resumed)
    defer { window.contentView = nil }
    try await checkPassiveOutput(resumed, window: window, file: setup.tree.appending(path: "input-witness"))
    resumed.insertText("printf '%s\\n' \"$$\" \"$PWD\" > second.tmp && mv second.tmp second\r")
    let second = setup.tree.appending(path: "second")
    try await waitFor("input after reattaching") { FileManager.default.fileExists(atPath: second.path) }
    let afterResume = try String(contentsOf: second, encoding: .utf8)
    #expect(afterResume == first)
    try await checkLiveQuery(resumed, folder: setup.tree)
  }

  private func checkSignals(
    _ workspace: Workspace, shell: LocalShell, terminal: LocalTerminal, setup: Setup
  ) async throws {
    let pane = try #require(workspace.layout.focused)
    let update = "\u{1B}]7;" + setup.repo.absoluteString + "\u{7}\u{1B}]9;4;1;42\u{7}"
    terminal.dataReceived(slice: Array(update.utf8)[...])
    let expectedPath = setup.repo.standardizedFileURL.path
    try await waitFor("live directory and progress in the local tab and sidebar") {
      workspace.openInFolder.map { URL(filePath: $0).standardizedFileURL.path } == expectedPath &&
        workspace.sessionState(for: pane) == .working &&
        workspace.local?.attachment(for: shell.id)?.signals.progress?.progress == 42
    }
    #expect(workspace.tabTitle(for: pane) == setup.repo.lastPathComponent)
    #expect(workspace.tabTooltip(for: pane) == workspace.openInFolder)
    #expect(workspace.folderContext == setup.tree.path)
  }

  private func checkDimensions(_ setup: Setup) throws {
    let device = try String(contentsOf: setup.tree.appending(path: "terminal-device"), encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let initial = try Data(contentsOf: setup.tree.appending(path: "dimensions"))
    try #require(device.wholeMatch(of: /\/dev\/ttys[0-9]+/) != nil)
    #expect(LocalCommand.read("/bin/stty", ["-f", device, "size"]) == initial)
  }

  @Test func addedWorkingFolderSurvivesRelaunchWithoutStartingAShell() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let plain = setup.root.appending(path: "scratch")
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: false)
    let workspace = setup.workspace()
    workspace.chooseFolder(plain.path)
    workspace.local?.rememberFolder(plain.path)
    let reopened = try #require(setup.workspace().local)
    await reopened.refresh()
    #expect(reopened.folder == plain.path)
    #expect(reopened.repos.first { $0.id == plain.path }?.kind == .folder)
    #expect(reopened.terminal == nil && reopened.sessions.isEmpty)
    try FileManager.default.removeItem(at: plain)
    #expect(reopened.start() == nil && reopened.sessions.isEmpty)
  }

  func waitFor(_ step: String, _ matches: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(35)
    while ContinuousClock.now < deadline {
      if matches() {
        return
      }
      try await Task.sleep(for: .milliseconds(70))
    }
    throw Failure(step: step)
  }

  struct Failure: Error { let step: String }
}
