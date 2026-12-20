import AppKit
import Carbon.HIToolbox
import SwiftTerm
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalEditingKeyTests {
  private static let left = "\u{F702}" // NSLeftArrowFunctionKey
  private static let right = "\u{F703}" // NSRightArrowFunctionKey
  private static let delete = "\u{7F}"
  private static let arrow: NSEvent.ModifierFlags = [.function, .numericPad]

  private struct Chord {
    let code: UInt16
    let flags: NSEvent.ModifierFlags
    let bytes: [UInt8]?
    init(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ bytes: [UInt8]?) {
      self.code = code
      self.flags = flags
      self.bytes = bytes
    }
  }

  @Test func tableMatchesCommonMacTerminals() {
    let cases: [Chord] = [
      Chord(UInt16(kVK_Delete), .command, [0x15]),
      Chord(UInt16(kVK_LeftArrow), [.command, .function, .numericPad], [0x01]),
      Chord(UInt16(kVK_RightArrow), [.command, .function, .numericPad], [0x05]),
      Chord(UInt16(kVK_LeftArrow), [.option, .function, .numericPad], [0x1B, 0x62]),
      Chord(UInt16(kVK_RightArrow), [.option, .function, .numericPad], [0x1B, 0x66]),
      Chord(UInt16(kVK_Delete), .option, [0x1B, 0x7F]),
      // Caps Lock does not change the chord.
      Chord(UInt16(kVK_Delete), [.command, .capsLock], [0x15]),
      // Plain keys, other chords and menu shortcuts stay with the encoder or the menu.
      Chord(UInt16(kVK_Delete), [], nil),
      Chord(UInt16(kVK_LeftArrow), Self.arrow, nil),
      Chord(UInt16(kVK_LeftArrow), [.command, .shift], nil),
      Chord(UInt16(kVK_LeftArrow), [.option, .shift], nil),
      Chord(UInt16(kVK_LeftArrow), [.command, .option], nil),
      Chord(UInt16(kVK_Delete), [.control, .option], nil),
      Chord(UInt16(kVK_UpArrow), .command, nil),
      Chord(UInt16(kVK_ANSI_C), .command, nil),
      Chord(UInt16(kVK_ANSI_V), .command, nil),
      Chord(UInt16(kVK_ANSI_T), .command, nil),
      Chord(UInt16(kVK_ANSI_W), .command, nil),
      Chord(UInt16(kVK_ANSI_N), .command, nil),
      Chord(UInt16(kVK_ANSI_K), .command, nil),
    ]
    for chord in cases {
      let bytes = TerminalEditingKeys.bytes(keyCode: chord.code, modifiers: chord.flags)
      #expect(bytes == chord.bytes, "key \(chord.code) \(chord.flags)")
    }
  }

  @Test func pairedPaneSendsEditingChordsAndDropsMenuShortcuts() throws {
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let pasteboard = NSPasteboard(name: .init("local.tamok.test." + UUID().uuidString))
    defer { pasteboard.releaseGlobally() }
    let grid = MacTerminalSurface.KeyboardGrid(pasteboard: pasteboard)
    window.contentView = grid
    #expect(window.makeFirstResponder(grid))
    var sent = Data()
    grid.onInput = { sent.append($0) }
    #expect(try grid.performKeyEquivalent(with: window.key(Self.delete, code: UInt16(kVK_Delete), flags: .command)))
    try grid.keyDown(with: window.key(Self.left, code: UInt16(kVK_LeftArrow), flags: Self.arrow.union(.option)))
    try grid.keyDown(with: window.key("x", code: UInt16(kVK_ANSI_X), flags: .command))
    #expect(try !grid.performKeyEquivalent(with: window.key("c", code: UInt16(kVK_ANSI_C), flags: .command)))
    #expect(sent == Data([0x15, 0x1B, 0x62]))
  }

  @Test func copyNeedsASelectionAndUsesTheSuppliedPasteboard() throws {
    _ = NSApplication.shared
    let pasteboard = NSPasteboard(name: .init("local.tamok.test." + UUID().uuidString))
    defer { pasteboard.releaseGlobally() }
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let terminal = LocalTerminal(pasteboard: pasteboard)
    window.contentView = terminal
    #expect(window.makeFirstResponder(terminal))
    terminal.renderer.feed(text: "hello world")
    let copy = #selector(MacTerminalSurface.KeyboardGrid.copy(_:))
    let copyItem = NSMenuItem(title: "Copy", action: copy, keyEquivalent: "c")
    let commandC = try window.key("c", code: UInt16(kVK_ANSI_C), flags: .command)

    #expect(!terminal.validateMenuItem(copyItem))
    #expect(try !terminal.performKeyEquivalent(with: commandC))
    terminal.keyDown(with: commandC)
    #expect(pasteboard.string(forType: .string) == nil)

    terminal.renderer.setSelectionRange(start: Position(col: 0, row: 0), end: Position(col: 5, row: 0))
    #expect(terminal.validateMenuItem(copyItem))
    #expect(try terminal.performKeyEquivalent(with: commandC))
    #expect(pasteboard.string(forType: .string) == "hello")
  }

  /// The fixture shell puts its PTY in raw mode so the line discipline cannot act on Control-U,
  /// then records exactly the bytes the terminal wrote.
  @Test func editingChordsReachAFixturePTYAndCommandShortcutsDoNot() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appending(path: "tamok-keys-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let output = directory.appending(path: "received")
    let expected: [UInt8] = [0x15, 0x01, 0x05, 0x1B, 0x62, 0x1B, 0x66, 0x1B, 0x7F]

    let pasteboard = NSPasteboard(name: .init("local.tamok.test." + UUID().uuidString))
    defer { pasteboard.releaseGlobally() }
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let terminal = LocalTerminal(pasteboard: pasteboard)
    window.contentView = terminal
    #expect(window.makeFirstResponder(terminal))
    terminal.startProcess(
      executable: "/bin/sh",
      args: [
        "-c", "stty raw -echo && exec /bin/dd of=\"$1\" bs=1 count=\(expected.count) 2>/dev/null",
        "sh", output.path,
      ],
      environment: ["PATH=/usr/bin:/bin", "LANG=C"],
      currentDirectory: directory.path
    )
    defer { terminal.terminate() }
    // dd creates its output only after stty has switched the PTY to raw mode.
    try await waitUntil { FileManager.default.fileExists(atPath: output.path) }

    // Sent first: a leak would shift every expected byte.
    try terminal.keyDown(with: window.key("x", code: UInt16(kVK_ANSI_X), flags: .command))
    try terminal.keyDown(with: window.key("t", code: UInt16(kVK_ANSI_T), flags: .command))
    #expect(try !terminal.performKeyEquivalent(with: window.key("c", code: UInt16(kVK_ANSI_C), flags: .command)))
    try terminal.keyDown(with: window.key("c", code: UInt16(kVK_ANSI_C), flags: .command))

    #expect(try terminal.performKeyEquivalent(with: window.key(Self.delete, code: UInt16(kVK_Delete), flags: .command)))
    #expect(try terminal.performKeyEquivalent(
      with: window.key(Self.left, code: UInt16(kVK_LeftArrow), flags: Self.arrow.union(.command))
    ))
    try terminal.keyDown(with: window.key(Self.right, code: UInt16(kVK_RightArrow), flags: Self.arrow.union(.command)))
    try terminal.keyDown(with: window.key(Self.left, code: UInt16(kVK_LeftArrow), flags: Self.arrow.union(.option)))
    try terminal.keyDown(with: window.key(Self.right, code: UInt16(kVK_RightArrow), flags: Self.arrow.union(.option)))
    try terminal.keyDown(with: window.key(Self.delete, code: UInt16(kVK_Delete), flags: .option))

    try await waitUntil { ((try? Data(contentsOf: output)) ?? Data()).count >= expected.count }
    let received = try [UInt8](Data(contentsOf: output))
    print("fixture PTY received \(received.map { String(format: "%02x", $0) }.joined(separator: " "))")
    #expect(received == expected)
    #expect(pasteboard.string(forType: .string) == nil)
  }

  @Test func shiftEnterSelectsKittyModifyOtherKeysOrLineFeedByActiveMode() {
    for code in [UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter)] {
      #expect(
        TerminalEditingKeys.shiftEnterBytes(keyCode: code, modifiers: .shift, kittyKeyboardActive: true)
          == Array("\u{1B}[13;2u".utf8)
      )
      #expect(
        TerminalEditingKeys.shiftEnterBytes(
          keyCode: code, modifiers: .shift, kittyKeyboardActive: false, modifyOtherKeysLevel: 2
        ) == Array("\u{1B}[27;2;13~".utf8)
      )
      #expect(
        TerminalEditingKeys.shiftEnterBytes(
          keyCode: code, modifiers: .shift, kittyKeyboardActive: false, modifyOtherKeysLevel: 1
        ) == Array("\u{1B}[27;2;13~".utf8)
      )
      #expect(
        TerminalEditingKeys.shiftEnterBytes(
          keyCode: code, modifiers: .shift, kittyKeyboardActive: false, modifyOtherKeysLevel: 0
        ) == [0x0A]
      )
      // Caps Lock does not interfere with Shift+Enter; plain Enter and other chords stay untouched.
      #expect(
        TerminalEditingKeys.shiftEnterBytes(
          keyCode: code, modifiers: [.shift, .capsLock], kittyKeyboardActive: false
        ) == [0x0A]
      )
      #expect(TerminalEditingKeys.shiftEnterBytes(keyCode: code, modifiers: [], kittyKeyboardActive: true) == nil)
      #expect(
        TerminalEditingKeys.shiftEnterBytes(
          keyCode: code, modifiers: [.command, .shift], kittyKeyboardActive: false
        ) == nil
      )
    }
  }

  @Test func modifyOtherKeysTrackerParsesSplitChunksAndResets() {
    var tracker = ModifyOtherKeysTracker()
    #expect(tracker.level == 0)

    tracker.feed(Array("\u{1B}[>4".utf8)[...])
    #expect(tracker.level == 0)
    tracker.feed(Array(";2m".utf8)[...])
    #expect(tracker.level == 2)

    // Unrelated SGR or private CSI sequences do not disturb level.
    tracker.feed(Array("\u{1B}[32mhello\u{1B}[>1u".utf8)[...])
    #expect(tracker.level == 2)

    tracker.feed(Array("\u{1B}[>4;1m".utf8)[...])
    #expect(tracker.level == 1)
    tracker.feed(Array("\u{1B}[>4;0m".utf8)[...])
    #expect(tracker.level == 0)
    tracker.feed(Array("\u{1B}[>4;2m\u{1B}[!p".utf8)[...])
    #expect(tracker.level == 0)
    tracker.feed(Array("\u{1B}[>4;2m\u{1B}c".utf8)[...])
    #expect(tracker.level == 0)
  }

  @Test func localAndPairedTerminalsSendShiftEnterNewlineAcrossAllModes() async throws {
    _ = NSApplication.shared
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let pasteboard = NSPasteboard(name: .init("local.tamok.test." + UUID().uuidString))
    defer { pasteboard.releaseGlobally() }

    // 1. Paired pane (KeyboardGrid): Shift+Return sends LF (0x0A).
    let grid = MacTerminalSurface.KeyboardGrid(pasteboard: pasteboard)
    window.contentView = grid
    #expect(window.makeFirstResponder(grid))
    var pairedSent = Data()
    grid.onInput = { pairedSent.append($0) }
    try grid.keyDown(with: window.key("\r", code: UInt16(kVK_Return), flags: .shift))
    #expect(pairedSent == Data([0x0A]))

    // 2. LocalTerminal: legacy -> LF, modifyOtherKeys -> CSI 27;2;13~, Kitty -> CSI 13;2u.
    let directory = FileManager.default.temporaryDirectory.appending(path: "tamok-shift-enter-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let output = directory.appending(path: "received")
    let expected: [UInt8] = [0x0A] + Array("\u{1B}[27;2;13~".utf8) + Array("\u{1B}[13;2u".utf8)

    let terminal = LocalTerminal(pasteboard: pasteboard)
    window.contentView = terminal
    #expect(window.makeFirstResponder(terminal))
    terminal.startProcess(
      executable: "/bin/sh",
      args: [
        "-c", "stty raw -echo && exec /bin/dd of=\"$1\" bs=1 count=\(expected.count) 2>/dev/null",
        "sh", output.path,
      ],
      environment: ["PATH=/usr/bin:/bin", "LANG=C"],
      currentDirectory: directory.path
    )
    defer { terminal.terminate() }
    try await waitUntil { FileManager.default.fileExists(atPath: output.path) }

    try terminal.keyDown(with: window.key("\r", code: UInt16(kVK_Return), flags: .shift))
    terminal.dataReceived(slice: Array("\u{1B}[>4;2m".utf8)[...])
    try terminal.keyDown(with: window.key("\r", code: UInt16(kVK_Return), flags: .shift))
    terminal.dataReceived(slice: Array("\u{1B}[>1u".utf8)[...])
    try terminal.keyDown(with: window.key("\r", code: UInt16(kVK_Return), flags: .shift))

    try await waitUntil { ((try? Data(contentsOf: output)) ?? Data()).count >= expected.count }
    let received = try [UInt8](Data(contentsOf: output))
    #expect(received == expected)
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
      try #require(ContinuousClock.now < deadline, "fixture PTY timed out")
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
