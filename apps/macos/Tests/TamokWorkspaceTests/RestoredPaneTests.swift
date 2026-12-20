import AppKit
import Darwin
import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Relaunching restores each folder's splits and tabs. A split whose shell survived shows it live again without
/// Resume Terminal. A shell whose daemon is gone shows the ended placeholder. Restoring types nothing.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct RestoredPaneTests {
  private struct Shells {
    let setup: LocalWorktreeTests.Setup
    let zmx: ZmxInstallation

    func records(_ name: String) -> [String] {
      let text = try? String(contentsOf: setup.root.appending(path: name), encoding: .utf8)
      return (text ?? "").split(separator: "\n").map(String.init)
    }

    func socket(_ shell: LocalShell) -> String {
      setup.sockets.appending(path: shell.name).path
    }

    /// The child PID `zmx ls` reports for each session. `ls` removes sockets nothing listens on, so call it only
    /// while every daemon runs.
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

    /// The zmx daemon is the parent of the child it started.
    func daemon(of child: pid_t) throws -> pid_t {
      let parent = LocalCommand.read("/bin/ps", ["-o", "ppid=", "-p", String(child)])
        .flatMap { String(bytes: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
      let daemon = try #require(parent.flatMap { pid_t($0) })
      try #require(isZmx(daemon), "The parent of \(child) is not a zmx daemon")
      return daemon
    }

    func isZmx(_ pid: pid_t) -> Bool {
      let command = LocalCommand.read("/bin/ps", ["-o", "comm=", "-p", String(pid)])
        .flatMap { String(bytes: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
      return command.map { URL(filePath: $0).lastPathComponent == "zmx" } ?? false
    }
  }

  /// The three shells in start order: the left split's selected tab, its hidden tab, and the focused right split.
  private struct Trio {
    let kept: LocalShell
    let replaced: LocalShell
    let killed: LocalShell

    static func key(_ shell: LocalShell) -> HostSessionKey {
      Workspace.key(for: shell.id)
    }
  }

  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func relaunchReattachesSurvivingShellsAndShowsEndedOnes() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    try writeShell(setup)
    let first = setup.workspace()
    let local = try #require(first.local)
    defer { local.detach() }
    let (shells, trio) = try await openThreeShells(first, setup: setup)
    let layout = first.layout
    let children = shells.children()
    let keptPID = try #require(children[trio.kept.name])
    var daemons = try [trio.kept, trio.replaced, trio.killed].map {
      try shells.daemon(of: #require(children[$0.name]))
    }
    defer {
      for daemon in daemons where shells.isZmx(daemon) {
        kill(daemon, SIGKILL)
      }
    }
    first.hideReaders()
    // While the workspace is closed, one daemon is killed and leaves its socket behind, as after a Mac restart.
    try #require(kill(daemons[2], SIGKILL) == 0)
    try await wait("killed daemon exited") { kill(daemons[2], 0) != 0 }
    daemons.removeLast()
    try #require(SocketIdentity(shells.socket(trio.killed)) == trio.killed.socket)
    // Another listener takes over the hidden tab's name while its daemon runs on, unreachable.
    try #require(unlink(shells.socket(trio.replaced)) == 0)
    let impostor = try listen(at: shells.socket(trio.replaced))
    defer { close(impostor) }

    let second = setup.workspace()
    let again = try #require(second.local)
    defer { again.detach() }
    await second.start(restoring: nil)
    let app = NSApplication.shared
    let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previous = app.accessibilityAttributeValue(enhanced) as? Bool ?? false
    app.accessibilitySetValue(true, forAttribute: enhanced)
    defer { app.accessibilitySetValue(previous, forAttribute: enhanced) }
    let ui = MenuFixture(workspace: second, accessible: true)
    defer { ui.window.close() }
    #expect(second.layout == layout && again.terminal == nil)
    await again.refresh()
    try await checkRestoredSplits(second, ui: ui, trio: trio)
    try checkHiddenTab(second, trio: trio, impostor: impostor)
    try await checkKeptShellAndClose(second, ui: ui, pid: keptPID, trio: trio, shells: shells)
  }

  /// The left split selects the kept shell and hides a second tab. The right split, focused, holds the third.
  private func openThreeShells(_ workspace: Workspace, setup: LocalWorktreeTests.Setup) async throws -> (Shells, Trio) {
    let local = try #require(workspace.local)
    await workspace.start(restoring: nil)
    await local.refresh()
    let shells = try Shells(
      setup: setup, zmx: #require(local.backend, "Requires the compatible zmx used by the local PTY fixture")
    )
    workspace.chooseFolder(setup.root.path)
    workspace.newTerminal()
    workspace.newTerminal()
    let left = workspace.layout.panes
    try #require(left.count == 2)
    workspace.layout.focus(left[0].id)
    workspace.split()
    try await wait("three shells and their sockets") {
      shells.records("starts").count == 3 && local.sessions.count == 3 && !local.isStartingTerminal
    }
    let trio = Trio(kept: local.sessions[0], replaced: local.sessions[1], killed: local.sessions[2])
    try #require([trio.kept, trio.replaced, trio.killed].allSatisfy { $0.socket != nil })
    let layout = workspace.layout
    try #require(layout.splits.map { $0.tabs.compactMap(\.key) } == [
      [Trio.key(trio.kept), Trio.key(trio.replaced)], [Trio.key(trio.killed)],
    ])
    try #require(layout.visible.compactMap(\.key) == [Trio.key(trio.kept), Trio.key(trio.killed)])
    try #require(layout.focused?.key == Trio.key(trio.killed))
    return (shells, trio)
  }

  /// The kept shell is live in its split again, without Resume Terminal. The focused split's shell has ended, so
  /// nothing takes input. The hidden tab stays detached until it is shown.
  private func checkRestoredSplits(_ workspace: Workspace, ui: MenuFixture, trio: Trio) async throws {
    let local = try #require(workspace.local)
    let view = try #require(local.attachment(for: trio.kept.id))
    #expect(local.hasEnded(trio.killed) && local.attachment(for: trio.killed.id) == nil)
    #expect(local.terminal == nil && !view.acceptsInput())
    #expect(!local.hasEnded(trio.replaced) && local.attachment(for: trio.replaced.id) == nil)
    try await ui.eventually { ui.terminals().map(ObjectIdentifier.init) == [ObjectIdentifier(view)] }
    try await ui.eventually { ui.element("local.ended") != nil && ui.element("local.closeEndedTab") != nil }
    #expect(ui.element("local.resumeTerminal") == nil)
  }

  /// Showing the hidden tab checks its socket. The replacement is never connected to.
  private func checkHiddenTab(_ workspace: Workspace, trio: Trio, impostor: Int32) throws {
    let local = try #require(workspace.local)
    let pane = try #require(workspace.layout.panes.first { $0.key == Trio.key(trio.replaced) })
    workspace.layout.focus(pane.id)
    #expect(local.hasEnded(trio.replaced) && local.attachment(for: trio.replaced.id) == nil)
    let connection = accept(impostor, nil, nil)
    let refusal = errno
    #expect(connection == -1 && refusal == EAGAIN)
  }

  /// The kept shell is the same process, and the first line it reads is the one typed now. Close Tab then removes
  /// the ended split; the shell records stay.
  private func checkKeptShellAndClose(
    _ workspace: Workspace, ui: MenuFixture, pid: pid_t, trio: Trio, shells: Shells
  ) async throws {
    let local = try #require(workspace.local)
    let view = try #require(local.attachment(for: trio.kept.id))
    let pane = try #require(workspace.layout.panes.first { $0.key == Trio.key(trio.kept) })
    workspace.layout.focus(pane.id)
    #expect(local.terminal === view && view.acceptsInput())
    try await ui.eventually { ui.window.firstResponder === view }
    view.insertText("after\r")
    try await ui.eventually { !shells.records("replies").isEmpty }
    #expect(shells.records("replies") == ["\(pid) after"])
    let close = try #require(ui.element("local.closeEndedTab"))
    try #require(close.accessibilityPerformPress?() == true)
    try await ui.eventually { !workspace.layout.isSplit }
    #expect(workspace.layout.panes.compactMap(\.key) == [Trio.key(trio.kept), Trio.key(trio.replaced)])
    #expect(local.sessions.map(\.id) == [trio.kept, trio.replaced, trio.killed].map(\.id))
  }

  /// Each shell reports its PID, then records every line it receives with that PID.
  private func writeShell(_ setup: LocalWorktreeTests.Setup) throws {
    let script = setup.root.appending(path: "capture-cwd")
    try setup.fixture.write("""
    #!/bin/bash
    printf '%s\\n' "$$" >> "$HOME/starts"
    while IFS= read -r line; do printf '%s %s\\n' "$$" "$line" >> "$HOME/replies"; done
    """, at: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    try FileManager.default.createDirectory(at: setup.sockets, withIntermediateDirectories: false)
  }

  /// A non-blocking listener at `path`, so `accept` shows whether anything connected.
  private func listen(at path: String) throws -> Int32 {
    var address = sockaddr_un()
    let bytes = path.utf8
    try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(descriptor >= 0)
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0 && Darwin.listen(descriptor, 8) == 0 && fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0)
    return descriptor
  }

  private func wait(_ step: String, _ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + Readiness.deadline
    while !ready() {
      try #require(ContinuousClock.now < deadline, "Timed out waiting for \(step)")
      try await Task.sleep(for: .milliseconds(30))
    }
  }
}
