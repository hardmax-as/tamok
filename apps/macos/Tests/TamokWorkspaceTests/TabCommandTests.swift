import AppKit
import Darwin
import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Rename and close local terminal tabs, and open the selected checkout in an editor or its pull request (TAM-122).
/// Offscreen: the commands' context and availability, keyboard focus, no input from looking, and reopening a session.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TabCommandTests {
  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func renameCloseAndReopenKeepTheSessionAndTypeNothing() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    try writeShell(setup)
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    defer { local.detach() }
    await workspace.start(restoring: nil)
    await local.refresh()
    let shells = try Shells(setup: setup, zmx: #require(local.backend, "Requires the zmx the local PTY fixture uses"))
    workspace.chooseFolder(setup.root.path)
    let ui = MenuFixture(workspace: workspace)
    defer { ui.window.close() }
    #expect(try !ui.enabled("Rename Tab…"), "no local tab to name yet")

    workspace.newTerminal()
    workspace.newTerminal()
    try await wait("two shells") {
      shells.records("starts").count == 2 && local.sessions.count == 2 && !local.isStartingTerminal
    }
    let (named, sibling) = (local.sessions[0], local.sessions[1])
    let pids = shells.children()
    let namedPID = try #require(pids[named.name])
    let siblingPID = try #require(pids[sibling.name])
    defer { shells.stop([namedPID, siblingPID]) }

    try checkRename(workspace, ui: ui, shell: named)
    try await checkCloseAndReopen(workspace, ui: ui, named: named, sibling: sibling)
    #expect(shells.children()[named.name] == namedPID && shells.children()[sibling.name] == siblingPID)
    // The name is part of the session's record, so the next launch reads it too.
    let next = LocalWorkspace(defaults: setup.defaults, home: setup.root, zmxCandidates: [])
    #expect(next.sessions.first { $0.id == named.id }?.customTitle == "API server")
    try await Task.sleep(for: .milliseconds(300))
    #expect(shells.records("replies").isEmpty, "a command typed into a shell")
  }

  /// Rename Tab… names the focused local tab; the name is one line of plain text and shows in the tab and sidebar.
  private func checkRename(_ workspace: Workspace, ui: MenuFixture, shell: LocalShell) throws {
    let local = try #require(workspace.local)
    workspace.select(Workspace.key(for: shell.id))
    #expect(try ui.enabled("Rename Tab…"))
    try ui.click("Rename Tab…")
    #expect(workspace.renamingTab == shell.id)
    // What the sheet's Rename button does with the typed text.
    local.rename(shell.id, to: "  API\nserver \u{1B}[31m ")
    workspace.renamingTab = nil
    let pane = try #require(workspace.layout.panes.first { $0.key == Workspace.key(for: shell.id) })
    #expect(workspace.tabTitle(for: pane) == "API server")
    let record = try #require(local.sessions.first { $0.id == shell.id })
    #expect(local.title(for: record) == "API server")
    #expect(local.activeID == shell.id, "the named tab keeps the keyboard")
  }

  /// Close Tab removes only the tab: the session and its shell stay, the sibling keeps its own and takes the keyboard.
  /// Selecting the session in the sidebar reopens it on the same shell, under its name.
  private func checkCloseAndReopen(
    _ workspace: Workspace, ui: MenuFixture, named: LocalShell, sibling: LocalShell
  ) async throws {
    let local = try #require(workspace.local)
    try ui.click("Close Tab")
    #expect(!workspace.layout.panes.contains { $0.key == Workspace.key(for: named.id) })
    #expect(local.sessions.map(\.id) == [named.id, sibling.id])
    try await wait("the sibling takes the keyboard") { local.activeID == sibling.id }
    workspace.select(Workspace.key(for: named.id))
    try await wait("the named session reattaches") { local.activeID == named.id }
    let pane = try #require(workspace.layout.panes.first { $0.key == Workspace.key(for: named.id) })
    #expect(workspace.tabTitle(for: pane) == "API server")
  }

  /// Close Tab asks first while the tab's terminal runs work, and an idle shell closes at once. Cancel keeps the tab;
  /// Close detaches it and its session keeps running.
  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func closeAsksOnlyWhileTheTabRunsWork() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    try writeShell(setup)
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    defer { local.detach() }
    await workspace.start(restoring: nil)
    await local.refresh()
    let shells = try Shells(setup: setup, zmx: #require(local.backend, "Requires the zmx the local PTY fixture uses"))
    workspace.chooseFolder(setup.root.path)
    let ui = MenuFixture(workspace: workspace)
    defer { ui.window.close() }
    try Data().write(to: setup.root.appending(path: "busy-next"))
    workspace.newTerminal()
    try await wait("the busy shell") { shells.records("starts").count == 1 && !local.isStartingTerminal }
    workspace.newTerminal()
    try await wait("the idle shell") { shells.records("starts").count == 2 && local.sessions.count == 2 }
    let (busy, idle) = (local.sessions[0], local.sessions[1])
    let pids = shells.children()
    defer { shells.stop(pids.values.map(\.self)) }

    workspace.select(Workspace.key(for: busy.id))
    let busyPane = try #require(workspace.layout.focused)
    try await wait("the build in the busy tab") { workspace.hasWork(busyPane) }
    try ui.click("Close Tab")
    #expect(workspace.closingTab == busyPane.id && workspace.layout.panes.contains(busyPane), "closed without asking")
    workspace.closingTab = nil // Cancel
    #expect(workspace.layout.panes.contains(busyPane))
    workspace.requestClose(busyPane.id)
    workspace.confirmClose()
    #expect(!workspace.layout.panes.contains(busyPane) && local.sessions.contains { $0.id == busy.id })
    #expect(shells.children()[busy.name] == pids[busy.name], "closing ended the busy session")

    workspace.select(Workspace.key(for: idle.id))
    let idlePane = try #require(workspace.layout.focused)
    try await wait("the idle shell's foreground") { local.attachment(for: idle.id)?.titles.knowsForeground == true }
    #expect(!workspace.hasWork(idlePane))
    try ui.click("Close Tab")
    #expect(workspace.closingTab == nil && !workspace.layout.panes.contains(idlePane))
    #expect(shells.records("replies").isEmpty, "a command typed into a shell")
  }

  @Test func openInAndOpenPullRequestFollowTheSelectedCheckout() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    let server = SettingsServer(lookups: nil, undecided: false)
    let local = LocalWorkspace(
      defaults: setup.defaults, home: setup.root, environment: setup.environment, zmxCandidates: []
    )
    let workspace = try Workspace(
      makeTransport: { _, _ in SettingsTransport(server: server) },
      records: OneRecord(endpoint: HostEndpoint(userInput: "http://127.0.0.1:47800")), defaults: setup.defaults,
      local: local
    )
    workspace.openIn = OpenInCatalog(fixed: [OpenInApp(id: "editor", name: "$EDITOR", kind: .editorVariable)])
    await workspace.start(restoring: nil)
    await local.refresh()
    let main = LocalRepositories.resolvedPath(setup.fixture.main.path)
    let sibling = LocalRepositories.resolvedPath(setup.fixture.sibling.path)
    workspace.chooseFolder(main)
    let ui = MenuFixture(workspace: workspace)
    defer { ui.window.close() }
    try await wait("the selected checkout") { workspace.folderContext == main }

    #expect(ui.title(startingWith: "Open in ") == "Open in $EDITOR")
    try ui.click("Open in $EDITOR")
    #expect(ui.openedIn == ["editor " + main])
    #expect(try !ui.enabled("Open Pull Request"), "no pull request identified for the checkout")

    let host = try #require(workspace.hosts.first)
    let link = "https://github.com/example/trails/pull/7"
    host.store.apply(.sessionUpdated(seq: 2, session: SessionSummary(
      id: "zmx:trails", title: "Review", agent: "claude", source: "zmx", cwd: main, state: .idle,
      statusSource: .hook, updatedAt: Date()
    ).withInboxRow(InboxRow(pullRequest: PullRequestBadge(number: 7, state: .open, url: link)))))
    #expect(try ui.enabled("Open Pull Request"))
    try ui.click("Open Pull Request")
    #expect(ui.openedURLs == [URL(string: link)])

    // Another checkout: Open In follows it, and the pull request belongs to the first one only.
    workspace.chooseFolder(sibling)
    try await wait("the sibling checkout") { workspace.folderContext == sibling }
    #expect(try !ui.enabled("Open Pull Request"))
    try ui.click("Open in $EDITOR")
    #expect(ui.openedIn == ["editor " + main, "editor " + sibling])
  }

  private func wait(_ step: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + Readiness.deadline
    while !condition() {
      try #require(ContinuousClock.now < deadline, "Timed out: \(step)")
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  /// A login shell that records its start and every line it reads.
  private func writeShell(_ setup: LocalWorktreeTests.Setup) throws {
    let script = setup.root.appending(path: "capture-cwd")
    // With a flag file, the shell runs a foreground job under job control instead, as a build would.
    try setup.fixture.write("""
    #!/bin/bash
    printf '%s\\n' "$$" >> "$HOME/starts"
    if [ -e "$HOME/busy-next" ]; then rm "$HOME/busy-next"; set -m; sleep 30; fi
    while IFS= read -r -t 30 line; do printf '%s %s\\n' "$$" "$line" >> "$HOME/replies"; done
    """, at: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    try FileManager.default.createDirectory(at: setup.sockets, withIntermediateDirectories: false)
  }

  struct Shells {
    let setup: LocalWorktreeTests.Setup
    let zmx: ZmxInstallation

    func records(_ name: String) -> [String] {
      let text = try? String(contentsOf: setup.root.appending(path: name), encoding: .utf8)
      return (text ?? "").split(separator: "\n").map(String.init)
    }

    /// The child PID `zmx ls` reports for each session.
    func children() -> [String: pid_t] {
      let list = LocalCommand.read(zmx.executable, ["ls"], environment: setup.environment)
        .flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
      var result: [String: pid_t] = [:]
      for line in list.split(separator: "\n") {
        let fields = line.trimmingCharacters(in: .whitespaces).split(separator: "\t")
        if let name = fields.first(where: { $0.hasPrefix("name=") })?.dropFirst(5),
           let pid = fields.first(where: { $0.hasPrefix("pid=") }).flatMap({ pid_t($0.dropFirst(4)) })
        {
          result[String(name)] = pid
        }
      }
      return result
    }

    /// Ends the test's zmx daemons and their child process groups.
    func stop(_ children: [pid_t]) {
      ZmxTestCleanup.stopProcessTree(children: children)
    }
  }
}
