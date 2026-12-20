import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// The substitute writes one receipt per exec. Removing its private home or creating "finish" lets it exit.
struct AgentFixture {
  let git: WorktreeFixture
  let sockets: URL
  let backend: ZmxInstallation
  let environment: [String: String]
  var home: URL {
    git.root
  }

  var bin: URL {
    home.appending(path: ".local/bin")
  }

  var records: [String] {
    ((try? String(contentsOf: home.appending(path: "starts"), encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }

  init(home: URL, sockets: URL) throws {
    git = try WorktreeFixture(root: home)
    self.sockets = sockets
    try FileManager.default.createDirectory(
      at: sockets,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "ZMX_DIR": sockets.path, "TAMOK_DATA_DIR": home.path]
    backend = try #require(LocalZmx.resolve(
      home: home,
      environment: environment,
      candidates: ZmxInstallation.candidates()
    ))
    try #require(backend.directory.path == sockets.path)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: bin.appending(path: "fixture-sh").path,
      withDestinationPath: "/bin/sh"
    )
  }

  func install(_ agent: StartAgent) throws {
    let path = bin.appending(component: agent.rawValue)
    let script = #"""
    #!/usr/bin/env fixture-sh
    test -t 0 && test -t 1 || exit 1
    printf '%s|%s|%s|%s\n' "$0" "$#" "$PWD" "$$" >> "$HOME/starts"
    echo "FIXTURE-AGENT-$$"
    while [ -d "$HOME" ] && [ ! -f "$HOME/finish" ]; do
      if IFS= read -r -t 1 reply; then printf 'REPLY-%s-%s\n' "$$" "$reply"; fi
    done

    """#
    try git.write(script, at: path)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
  }

  func inventory() throws -> String {
    let bytes = try #require(LocalCommand.read(backend.executable, ["ls"], environment: environment))
    return try #require(String(bytes: bytes, encoding: .utf8))
  }

  func workspace(_ defaults: UserDefaults) -> Workspace {
    let local = LocalWorkspace(
      defaults: defaults, home: home, environment: environment, zmxCandidates: [backend.executable],
      agentDirectories: [bin.path, "/usr/bin", "/bin"]
    )
    local.preferredBackend = .zmx
    return Workspace(defaults: defaults, local: local)
  }

  func pid(for agent: StartAgent, at folder: URL) throws -> String {
    let prefix = bin.appending(component: agent.rawValue).path + "|0|" + folder.path + "|"
    let row = try #require(records.first { $0.hasPrefix(prefix) })
    let pid = String(row.dropFirst(prefix.count))
    try #require(Int32(pid).map { $0 > 1 && kill($0, 0) == 0 } == true)
    return pid
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalAgentTests {
  private func withFixture(_ run: @MainActor (AgentFixture, UserDefaults) async throws -> Void) async throws {
    let home = URL(filePath: "/private/tmp/t109-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(
      at: home,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: home) }
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let fixture = try AgentFixture(home: home, sockets: home.appending(path: "sockets"))
    try await run(fixture, defaults)
  }

  #if DEBUG
    @Test func disposablePreviewUsesThePhysicalProgramAndSelectedLinkedCheckout() throws {
      let id = UUID().uuidString
      let directory = FileManager.default.temporaryDirectory.appending(path: id)
      try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
      )
      defer {
        UserDefaults(suiteName: "local.tamok.test." + id)?.removePersistentDomain(forName: "local.tamok.test." + id)
        try? FileManager.default.removeItem(at: directory)
      }
      let home = URL(filePath: LocalRepositories.resolvedPath(directory.path))
      let fixture = try WorktreeFixture(root: home)
      let bin = home.appending(path: ".local/bin")
      try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
      let program = bin.appending(path: "codex")
      try FileManager.default.createSymbolicLink(atPath: program.path, withDestinationPath: "/usr/bin/false")
      let workspace = TamokWorkspaceApp.disposableWorkspace(id)
      let local = try #require(workspace.local)
      workspace.chooseFolder(fixture.main.path)
      workspace.chooseFolder(fixture.sibling.path)
      let draft = LocalAgentDraft(local: local)
      #expect(draft.folder == fixture.sibling.path && draft.program?.executable == program.path)
      #expect(local.sessions.isEmpty && local.terminal == nil)
    }
  #endif

  @Test func finderAndInheritedPathsFindExecutablesWithoutRunningThem() throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let bin = home.appending(path: ".local/bin")
    let custom = home.appending(path: "custom bin")
    for directory in [bin, custom] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "codex")
      try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "/usr/bin/false")
    }
    let finder = LocalAgentProgram.directories(home: home, path: "/usr/bin:/bin")
    #expect(LocalAgentProgram(.codex, directories: finder)?.executable == bin.appending(path: "codex").path)
    let inherited = LocalAgentProgram.directories(home: home, path: "relative::" + custom.path)
    #expect(inherited.allSatisfy { $0.hasPrefix("/") })
    #expect(LocalAgentProgram(.codex, directories: inherited)?.executable == custom.appending(path: "codex").path)
  }

  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func previewCancelAndStaleChoicesPreserveTheWorktreesAndLegacyTab() async throws {
    try await withFixture { fixture, defaults in
      let folder = fixture.git.sibling.path
      let legacyID = UUID()
      let saved = Data(#"[{"id":"\#(legacyID.uuidString)","folder":"\#(folder)"}]"#.utf8)
      defaults.set(saved, forKey: "local.sessions")
      let workspace = fixture.workspace(defaults)
      let local = try #require(workspace.local)
      await local.refresh()
      workspace.chooseFolder(folder)
      let legacy = try #require(local.sessions.first)
      #expect(legacy.id == legacyID && legacy.title == "sibling")
      let inventory = try fixture.git.inventory()
      let empty = LocalAgentDraft(local: local)
      #expect(empty.programs.isEmpty && !empty.confirm(in: workspace))
      for agent in StartAgent.allCases {
        try fixture.install(agent)
      }
      let draft = LocalAgentDraft(local: local)
      #expect(draft.programs.map(\.agent) == StartAgent.allCases && draft.folder == folder)
      draft.cancel()
      #expect(!draft.confirm(in: workspace))
      let missing = LocalAgentDraft(local: local)
      missing.choice = .opencode
      try FileManager.default.removeItem(at: fixture.bin.appending(path: "opencode"))
      #expect(!missing.confirm(in: workspace) && missing.message?.contains("executable") == true)
      let stale = LocalAgentDraft(local: local)
      let moved = fixture.home.appending(path: "moved")
      try FileManager.default.moveItem(at: fixture.git.sibling, to: moved)
      #expect(!stale.confirm(in: workspace) && stale.message?.contains("worktree") == true)
      try FileManager.default.moveItem(at: moved, to: fixture.git.sibling)
      #expect(try fixture.git.inventory() == inventory)
      try fixture.git.checkOriginals()
      #expect(fixture.records.isEmpty && local.terminal == nil && local.sessions == [legacy])
      #expect(defaults.data(forKey: "local.sessions") == saved)
      #expect(try !fixture.inventory().contains("pid="))
    }
  }

  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func confirmedAgentKeepsItsPIDAcrossRestoration() async throws {
    try await withFixture { fixture, defaults in
      try fixture.install(.codex)
      let workspace = fixture.workspace(defaults)
      await workspace.start(restoring: nil)
      let local = try #require(workspace.local)
      await local.refresh()
      workspace.chooseFolder(fixture.git.sibling.path)
      let draft = LocalAgentDraft(local: local)
      try #require(draft.confirm(in: workspace))
      #expect(!draft.confirm(in: workspace))
      try await wait("agent receipt and socket") { fixture.records.count == 1 && local.sessions.first?.socket != nil }
      let pid = try fixture.pid(for: .codex, at: fixture.git.sibling)
      let shell = try #require(workspace.localShell(workspace.selection))
      #expect(shell.agent == .codex && local.sessions.count == 1)
      workspace.hideReaders()
      try await wait("first viewer detached") { try fixture.inventory().contains("clients=0") }
      let reopened = fixture.workspace(defaults)
      await reopened.start(restoring: nil)
      let restored = try #require(reopened.local)
      await restored.refresh()
      let saved = try #require(reopened.localShell(reopened.selection))
      // The restored agent tab reattaches without Resume Terminal.
      #expect(saved == shell && restored.activeID == shell.id && fixture.records.count == 1)
      try await verifyInteractiveReply(restored, fixture: fixture, pid: pid)
      #expect(try fixture.inventory().contains("pid=" + pid))
      reopened.chooseFolder(fixture.git.main.path)
      try fixture.install(.claude)
      let next = LocalAgentDraft(local: restored)
      next.choice = .claude
      try #require(next.confirm(in: reopened))
      try await wait("second agent receipt") { fixture.records.count == 2 }
      let sibling = try fixture.pid(for: .claude, at: fixture.git.main)
      #expect(sibling != pid && restored.sessions.count == 2 && restored.sessions.last?.id != shell.id)
      #expect(try fixture.inventory().contains("pid=" + pid))
      try fixture.git.write("", at: fixture.home.appending(path: "finish"))
      try await wait("both fixture agents to exit") { try !fixture.inventory().contains("pid=") }
      restored.resume(saved)
      #expect(restored.agentUnavailable(saved) && fixture.records.count == 2)
      try fixture.git.checkOriginals()
    }
  }

  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func earlyQuitSavesTheStartingAgent() async throws {
    try await withFixture { fixture, defaults in
      try fixture.install(.codex)
      let workspace = fixture.workspace(defaults)
      await workspace.start(restoring: nil)
      let local = try #require(workspace.local)
      await local.refresh()
      workspace.chooseFolder(fixture.git.sibling.path)
      try #require(LocalAgentDraft(local: local).confirm(in: workspace))
      let pending = try #require(local.sessions.first)
      try #require(local.isStartingTerminal && pending.socket == nil)
      // The app delegate delays normal quit until this same task has saved the socket identity.
      await local.finishStartingTerminals()
      try #require(!local.isStartingTerminal && local.sessions.first?.socket != nil)
      workspace.hideReaders()
      let reopened = fixture.workspace(defaults)
      await reopened.start(restoring: nil)
      let again = try #require(reopened.local)
      await again.refresh()
      let saved = try #require(reopened.localShell(reopened.selection))
      defer { again.detach() }
      // The restored tab reattaches without Resume Terminal.
      try #require(saved.id == pending.id && saved.socket == local.sessions.first?.socket)
      try #require(again.activeID == pending.id)
      try await wait("agent receipt") { fixture.records.count == 1 }
      let pid = try fixture.pid(for: .codex, at: fixture.git.sibling)
      #expect(try fixture.inventory().contains("pid=" + pid) && fixture.records.count == 1)
    }
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_LOCAL_ZMX_HOST"] != nil))
  func alreadyPairedReaderDiscoversConfirmedAgent() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_LOCAL_ZMX_HOST"])
    try await withFixture { fixture, defaults in
      let host = try DisposableHost(binary: URL(filePath: path), name: "Agent fixture")
      defer { try? host.remove() }
      try await host.start(zmx: fixture.sockets)
      let store = HostStore()
      let reader = try await host.pairedReader(store)
      try await wait("reader to connect") { store.connection.isLive }
      try fixture.install(.opencode)
      let workspace = fixture.workspace(defaults)
      let local = try #require(workspace.local)
      await local.refresh()
      workspace.chooseFolder(fixture.git.sibling.path)
      try #require(LocalAgentDraft(local: local).confirm(in: workspace))
      defer { local.detach() }
      let shell = try #require(local.sessions.first)
      let prefix = "zmx:" + shell.name + "~"
      try await wait("agent discovery") { store.sessions.keys.contains { $0.hasPrefix(prefix) } }
      let id = try #require(store.sessions.keys.first { $0.hasPrefix(prefix) })
      let pid = try fixture.pid(for: .opencode, at: fixture.git.sibling)
      await reader.subscribe(sessionId: id)
      try await wait("agent screen on paired reader") { store.screens[id]?.vt.contains("FIXTURE-AGENT-" + pid) == true }
      #expect(fixture.records.count == 1 && workspace.hosts.isEmpty)
      #expect(try host.pairedIDs().count == 1)
      await reader.stop()
    }
  }

  private func verifyInteractiveReply(_ local: LocalWorkspace, fixture: AgentFixture, pid: String) async throws {
    let view = try #require(local.terminal)
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    window.contentView = view
    defer { window.contentView = nil }
    try #require(!window.isVisible && window.makeFirstResponder(view))
    try await wait("resumed viewer attached") { try fixture.inventory().contains("clients=1") }
    view.insertText("ping\r")
    try await wait("resumed PTY rendered reply from original PID") {
      let renderer = view.renderer
      return renderer.visibleRowsText(0 ..< renderer.terminalDimensions.rows)
        .contains { $0.contains("REPLY-" + pid + "-ping") }
    }
  }

  private func wait(_ step: String, _ ready: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(40)
    while try !ready() {
      try #require(ContinuousClock.now < deadline, "Timed out waiting for \(step)")
      try await Task.sleep(for: .milliseconds(50))
    }
  }
}
