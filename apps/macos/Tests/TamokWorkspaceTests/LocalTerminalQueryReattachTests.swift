import Foundation
@testable import TamokWorkspace
import Testing

/// Terminal queries around reattaching, against real zmx (TAM-192).
extension LocalTerminalTests {
  func checkPassiveOutput(_ terminal: LocalTerminal, window: FixtureKeyboardWindow, file: URL) async throws {
    // zmx redraws the screen for the new viewer and replays none of the queries written while it was away
    // (TAM-192), so the restored tab, although it answers live queries, has nothing to answer.
    try await waitFor("restored terminal output, including what followed the queries") {
      terminal.renderer.visibleRowsText(0 ..< terminal.renderer.terminalDimensions.rows)
        .contains { $0.contains("QUERIES-WHILE-DETACHED") }
    }
    try await Task.sleep(for: .milliseconds(300))
    try terminal.keyDown(with: window.key("k"))
    // Text input after a key, as an input method commits it (TAM-189, #245).
    let noReplacement = NSRange(location: NSNotFound, length: 0)
    terminal.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: noReplacement)
    terminal.insertText(NSAttributedString(string: "日本"), replacementRange: noReplacement)
    terminal.insertText(NSAttributedString(string: " spoken text"), replacementRange: noReplacement)
    terminal.insertText("\r")
    try await waitFor("native key reached the restored PTY") {
      FileManager.default.fileExists(atPath: file.deletingLastPathComponent().appending(path: "input-done").path)
    }
    #expect(try Data(contentsOf: file) == Data("k日本 spoken text".utf8))
    #expect(!window.isVisible)
  }

  /// Detaches the first window's viewer, then lets the shell write its queries with nobody attached (TAM-192).
  func writeQueriesWhileDetached(_ local: LocalWorkspace, setup: Setup) async throws {
    // A paired host may hold its own silent attachment, so count only this window's viewer leaving.
    let before = try #require(setup.list().firstMatch(of: /clients=(\d+)/).flatMap { Int($0.1) })
    local.detach()
    try await waitFor("viewer detached") {
      setup.list().firstMatch(of: /clients=(\d+)/).flatMap { Int($0.1) } == before - 1
    }
    FileManager.default.createFile(atPath: setup.tree.appending(path: "detached").path, contents: nil)
    try await waitFor("queries written with no viewer") {
      FileManager.default.fileExists(atPath: setup.tree.appending(path: "queries-written").path)
    }
  }

  /// Each live query gets exactly one reply through zmx, from the attached tab: zmx answers device attributes only
  /// while no viewer is attached (TAM-192).
  func checkLiveQuery(_ terminal: LocalTerminal, folder: URL) async throws {
    terminal.insertText(
      #"stty raw -echo min 0 time 20; printf '\033[c\033[6n'; cat > live-reply; stty sane; touch live-done"# + "\r"
    )
    try await waitFor("live queries answered") {
      FileManager.default.fileExists(atPath: folder.appending(path: "live-done").path)
    }
    let reply = try String(contentsOf: folder.appending(path: "live-reply"), encoding: .ascii)
    #expect(reply.matches(of: #/\x1B\[\?[\d;]*c/#).count == 1, "\(reply.debugDescription)")
    #expect(reply.matches(of: #/\x1B\[\d+;\d+R/#).count == 1, "\(reply.debugDescription)")
    #expect(reply.count == reply.matches(of: #/\x1B\[[?\d;]*[cR]/#).map(\.output.count).reduce(0, +))
  }
}
