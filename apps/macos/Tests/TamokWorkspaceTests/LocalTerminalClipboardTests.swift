import AppKit
import SwiftTerm
@testable import TamokWorkspace
import Testing

/// OSC 52 in Workspace local terminals (TAM-193): a program may copy within limits, and never reads the clipboard.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalTerminalClipboardTests {
  private static let secret = "token-from-the-users-clipboard"

  @Test func aProgramsClipboardQueryGetsNoReply() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    fixture.pasteboard.clearContents()
    fixture.pasteboard.setString(Self.secret, forType: .string)
    let reply = fixture.directory.appending(path: "reply")
    let done = fixture.directory.appending(path: "done")
    // Raw mode with a two-second read timeout: dd returns whatever the terminal answered, or nothing.
    fixture.terminal.startProcess(
      executable: "/bin/sh",
      args: [
        "-c",
        "stty raw -echo min 0 time 20 && printf '\\033]52;c;?\\007QUERY-SENT' && " +
          "/bin/dd of=\"$1\" bs=4096 count=1 2>/dev/null; touch \"$2\"",
        "sh", reply.path, done.path,
      ],
      environment: ["PATH=/usr/bin:/bin", "LANG=C"],
      currentDirectory: fixture.directory.path
    )
    defer { fixture.terminal.terminate() }
    try await waitUntil("the query reached the renderer") {
      fixture.terminal.renderer.visibleRowsText(0 ..< fixture.terminal.renderer.terminalDimensions.rows)
        .contains { $0.contains("QUERY-SENT") }
    }
    try await waitUntil("the program stopped waiting for a reply") {
      FileManager.default.fileExists(atPath: done.path)
    }
    let received = try Data(contentsOf: reply)
    #expect(received.isEmpty, "the program read \(received.count) bytes back")
    #expect(fixture.pasteboard.string(forType: .string) == Self.secret)
    #expect(fixture.terminal.titles.clipboardRead(source: fixture.terminal.renderer) == nil)
    #expect(fixture.terminal.titles.kittyClipboardCapabilities(source: fixture.terminal.renderer).isEmpty)
  }

  @Test func aProgramsCopyWithinTheLimitLandsOnTheClipboard() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    fixture.feed(copy: Data("copied by the program ✓".utf8))
    try await waitUntil("the copy landed") {
      fixture.pasteboard.string(forType: .string) == "copied by the program ✓"
    }
    let full = String(repeating: "a", count: LocalTerminal.maxProgramCopyBytes)
    fixture.feed(copy: Data(full.utf8))
    try await waitUntil("a copy of exactly the limit landed") {
      fixture.pasteboard.string(forType: .string) == full
    }
  }

  @Test func oversizedEmptyAndBinaryCopiesLeaveTheClipboardAlone() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    fixture.pasteboard.clearContents()
    fixture.pasteboard.setString(Self.secret, forType: .string)
    let before = fixture.pasteboard.changeCount
    fixture.feed(copy: Data(repeating: UInt8(ascii: "a"), count: LocalTerminal.maxProgramCopyBytes + 1))
    fixture.feed(copy: Data([0xFF, 0xFE, 0x00]))
    fixture.terminal.dataReceived(slice: Array("\u{1B}]52;c;\u{07}".utf8)[...])
    // Copies reach the clipboard in order, so once the marker lands the three above have been handled.
    fixture.feed(copy: Data("marker".utf8))
    try await waitUntil("the marker landed") { fixture.pasteboard.string(forType: .string) == "marker" }
    #expect(fixture.pasteboard.changeCount == before + 1)
  }

  @Test func aCopyOutsideTheKeyWindowIsDropped() {
    let fixture = Fixture()
    defer { fixture.remove() }
    fixture.pasteboard.clearContents()
    fixture.pasteboard.setString(Self.secret, forType: .string)
    fixture.window.fixtureIsKey = false
    fixture.terminal.programCopied(Data("from a background window".utf8))
    #expect(fixture.pasteboard.string(forType: .string) == Self.secret)
    fixture.window.contentView = nil
    fixture.terminal.programCopied(Data("from a hidden tab".utf8))
    #expect(fixture.pasteboard.string(forType: .string) == Self.secret)
    let shown = FixtureKeyboardWindow()
    shown.fixtureIsKey = true
    shown.contentView = fixture.terminal
    defer { shown.contentView = nil }
    fixture.terminal.programCopied(Data("from the key window".utf8))
    #expect(fixture.pasteboard.string(forType: .string) == "from the key window")
  }

  @Test func onlyTheSplitTakingKeyboardInputCanCopy() throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let left = fixture.terminal
    let right = LocalTerminal(pasteboard: fixture.pasteboard)
    let split = NSSplitView()
    fixture.window.contentView = split
    split.addArrangedSubview(left)
    split.addArrangedSubview(right)
    try #require(fixture.window.makeFirstResponder(right))
    try #require(left.window === right.window && right.hasKeyboardFocus)

    fixture.pasteboard.clearContents()
    fixture.pasteboard.setString(Self.secret, forType: .string)
    let before = fixture.pasteboard.changeCount
    left.titles.clipboardCopy(source: left.renderer, content: Data("from the background split".utf8))
    // During a focus change the first responder and the split selected for input can briefly differ.
    right.acceptsInput = { false }
    right.titles.clipboardCopy(source: right.renderer, content: Data("from the previous input owner".utf8))
    #expect(fixture.pasteboard.changeCount == before)
    #expect(fixture.pasteboard.string(forType: .string) == Self.secret)

    right.acceptsInput = { true }
    right.titles.clipboardCopy(source: right.renderer, content: Data("from the focused split".utf8))
    #expect(fixture.pasteboard.string(forType: .string) == "from the focused split")
  }

  private struct Fixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "tamok-osc52-" + UUID().uuidString)
    let pasteboard = NSPasteboard(name: .init("local.tamok.test." + UUID().uuidString))
    let window = FixtureKeyboardWindow()
    let terminal: LocalTerminal

    init() {
      _ = NSApplication.shared
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      terminal = LocalTerminal(pasteboard: pasteboard)
      window.fixtureIsKey = true
      window.contentView = terminal
    }

    /// An OSC 52 copy, delivered where SwiftTerm receives output from the attachment PTY.
    func feed(copy content: Data) {
      terminal.dataReceived(slice: Array(("\u{1B}]52;c;" + content.base64EncodedString() + "\u{07}").utf8)[...])
    }

    func remove() {
      window.contentView = nil
      pasteboard.releaseGlobally()
      try? FileManager.default.removeItem(at: directory)
    }
  }

  private func waitUntil(_ step: String, _ condition: () -> Bool) async throws {
    // As long as the other PTY tests in LocalTerminalTests: a loaded machine starts the shell late.
    let deadline = ContinuousClock.now + .seconds(35)
    while !condition() {
      try #require(ContinuousClock.now < deadline, "timed out: \(step)")
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
