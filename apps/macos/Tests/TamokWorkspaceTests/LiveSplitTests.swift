import AppKit
import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Two local shells in two splits, both drawing live, with input reaching only the focused split.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LiveSplitTests {
  private struct Shells {
    let setup: LocalWorktreeTests.Setup
    let workspace: Workspace
    let local: LocalWorkspace
    let ui: MenuFixture

    func records(_ name: String) -> [String] {
      let text = try? String(contentsOf: setup.root.appending(path: name), encoding: .utf8)
      return (text ?? "").split(separator: "\n").map(String.init)
    }

    func live() -> Set<ObjectIdentifier> {
      Set(ui.terminals().map(ObjectIdentifier.init))
    }
  }

  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func bothSplitsStayLiveAndOnlyTheFocusedSplitTakesInput() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    defer { local.detach() }
    try writeShell(setup)
    await workspace.start(restoring: nil)
    await local.refresh()
    try #require(local.backend != nil, "Requires the compatible zmx used by the local PTY fixture")
    workspace.chooseFolder(setup.root.path)
    let ui = MenuFixture(workspace: workspace)
    defer { ui.window.close() }
    let shells = Shells(setup: setup, workspace: workspace, local: local, ui: ui)
    let (left, right) = try await openSplit(shells)
    let pids = shells.records("starts")
    right.insertText("right-1\r")
    try await ui.eventually { shells.records("replies") == [pids[1] + " right-1"] }
    // Focus Other Split hands the keyboard over without remounting either terminal.
    try ui.click("Focus Other Split")
    try await ui.eventually { ui.window.firstResponder === left }
    #expect(left.acceptsInput() && !right.acceptsInput() && shells.live().count == 2)
    right.keyboardRouter(sendText: "ignored\r")
    left.insertText("left-1\r")
    // A click into the other split's terminal focuses that split before any key reaches it.
    ui.window.makeFirstResponder(right)
    #expect(workspace.layout.focused == workspace.layout.splits.last?.selected && right.acceptsInput())
    right.insertText("right-2\r")
    try await ui.eventually { shells.records("replies").count == 3 }
    try await Task.sleep(for: .milliseconds(300))
    let expected = [pids[0] + " left-1", pids[1] + " right-1", pids[1] + " right-2"]
    #expect(shells.records("replies").sorted() == expected.sorted())
    await local.finishStartingTerminals()
  }

  /// Each shell reports its PID, then records every line it receives with that PID.
  private func writeShell(_ setup: LocalWorktreeTests.Setup) throws {
    let script = setup.root.appending(path: "capture-cwd")
    try setup.fixture.write("""
    #!/bin/bash
    printf '%s\\n' "$$" >> "$HOME/starts"
    while IFS= read -r -t 30 line; do printf '%s %s\\n' "$$" "$line" >> "$HOME/replies"; done
    """, at: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    try FileManager.default.createDirectory(at: setup.sockets, withIntermediateDirectories: false)
  }

  /// ⌘T, then Split Reader (⌘D): a second shell in the same folder, in a new split at half the window.
  private func openSplit(_ shells: Shells) async throws -> (LocalTerminal, LocalTerminal) {
    let ui = shells.ui
    try #require(try ui.key("t", code: 17))
    try await ui.eventually { shells.records("starts").count == 1 }
    let left = try #require(shells.local.terminal)
    try await ui.eventually { ui.window.firstResponder === left }
    try #require(try ui.key("d", code: 2))
    try await ui.eventually { shells.records("starts").count == 2 && shells.workspace.layout.isSplit }
    let right = try #require(shells.local.terminal)
    let folder = shells.setup.root.path
    #expect(right !== left && shells.local.sessions.map(\.folder) == [folder, folder])
    #expect(shells.workspace.layout.leadingShare == 0.5)
    // Both terminals are on screen. Only the focused split's terminal has the keyboard and takes input.
    try await ui.eventually { shells.live() == [ObjectIdentifier(left), ObjectIdentifier(right)] }
    try await ui.eventually { ui.window.firstResponder === right }
    #expect(right.acceptsInput() && !left.acceptsInput())
    return (left, right)
  }
}
