import AppKit
import Carbon.HIToolbox

/// macOS line-editing shortcuts that common Mac terminals translate before encoding a key.
/// The table applies in every keyboard mode so a program that enables the kitty protocol
/// still receives the readline bytes a Mac user expects.
nonisolated enum TerminalEditingKeys {
  static let deleteToLineStart: [UInt8] = [0x15] // Control-U
  static let lineStart: [UInt8] = [0x01] // Control-A
  static let lineEnd: [UInt8] = [0x05] // Control-E
  static let wordBack: [UInt8] = [0x1B, 0x62] // ESC b
  static let wordForward: [UInt8] = [0x1B, 0x66] // ESC f
  static let deleteWordBack: [UInt8] = [0x1B, 0x7F] // ESC DEL
  /// Kitty keyboard protocol CSI u sequence for Shift+Enter (`ESC [ 13 ; 2 u`).
  static let shiftEnterKitty: [UInt8] = [0x1B, 0x5B, 0x31, 0x33, 0x3B, 0x32, 0x75]
  /// xterm `modifyOtherKeys` sequence for Shift+Enter (`ESC [ 27 ; 2 ; 13 ~`).
  static let shiftEnterModifyOtherKeys: [UInt8] = [0x1B, 0x5B, 0x32, 0x37, 0x3B, 0x32, 0x3B, 0x31, 0x33, 0x7E]
  /// Universal newline fallback (`LF` / Control-J) accepted as a line break by Claude Code, Codex, OpenCode,
  /// Gemini/Antigravity, and Pi — including reattached sessions whose prior keyboard-mode stack was not replayed.
  static let shiftEnterLineFeed: [UInt8] = [0x0A]

  /// Returns the bytes for an exact Command or Option editing chord, or nil for every other key.
  /// Shift, Control and combined modifiers keep their usual meaning.
  static func bytes(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> [UInt8]? {
    let chord = modifiers.intersection([.shift, .control, .option, .command])
    switch (chord, Int(keyCode)) {
    case (.command, kVK_Delete): return deleteToLineStart
    case (.command, kVK_LeftArrow): return lineStart
    case (.command, kVK_RightArrow): return lineEnd
    case (.option, kVK_LeftArrow): return wordBack
    case (.option, kVK_RightArrow): return wordForward
    case (.option, kVK_Delete): return deleteWordBack
    default: return nil
    }
  }

  static func bytes(for event: NSEvent) -> [UInt8]? {
    guard event.type == .keyDown else { return nil }
    return bytes(keyCode: event.keyCode, modifiers: event.modifierFlags)
  }

  /// Returns newline bytes for an exact Shift+Return or Shift+KeypadEnter press, choosing the active protocol
  /// (Kitty CSI u -> xterm `modifyOtherKeys` -> LF / Ctrl-J), or `nil` for all other keys and modifier chords.
  static func shiftEnterBytes(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags,
    kittyKeyboardActive: Bool,
    modifyOtherKeysLevel: Int = 0
  ) -> [UInt8]? {
    let chord = modifiers.intersection([.shift, .control, .option, .command])
    guard chord == .shift, Int(keyCode) == kVK_Return || Int(keyCode) == kVK_ANSI_KeypadEnter else {
      return nil
    }
    if kittyKeyboardActive {
      return shiftEnterKitty
    }
    if modifyOtherKeysLevel >= 1 {
      return shiftEnterModifyOtherKeys
    }
    return shiftEnterLineFeed
  }

  static func shiftEnterBytes(
    for event: NSEvent,
    kittyKeyboardActive: Bool,
    modifyOtherKeysLevel: Int = 0
  ) -> [UInt8]? {
    guard event.type == .keyDown else { return nil }
    return shiftEnterBytes(
      keyCode: event.keyCode,
      modifiers: event.modifierFlags,
      kittyKeyboardActive: kittyKeyboardActive,
      modifyOtherKeysLevel: modifyOtherKeysLevel
    )
  }
}

/// Bounded streaming parser tracking xterm `modifyOtherKeys` (`CSI > 4 ; Ps m`) across PTY output chunks.
nonisolated struct ModifyOtherKeysTracker: Sendable {
  private enum State {
    case ground
    case escape
    case csi
  }

  private(set) var level = 0
  private var state: State = .ground
  private var buffer: [UInt8] = []
  private static let maxSequenceBytes = 24

  mutating func feed(_ bytes: ArraySlice<UInt8>) {
    for byte in bytes {
      step(byte)
    }
  }

  private mutating func step(_ byte: UInt8) {
    switch state {
    case .ground:
      if byte == 0x1B {
        state = .escape
      }
    case .escape:
      handleEscape(byte)
    case .csi:
      handleCSIByte(byte)
    }
  }

  private mutating func handleEscape(_ byte: UInt8) {
    if byte == 0x5B { // '['
      state = .csi
      buffer.removeAll(keepingCapacity: true)
    } else if byte == 0x63 { // 'c' (RIS full reset)
      level = 0
      state = .ground
    } else if byte != 0x1B {
      state = .ground
    }
  }

  private mutating func handleCSIByte(_ byte: UInt8) {
    if byte == 0x1B {
      state = .escape
      buffer.removeAll(keepingCapacity: true)
    } else if (0x40 ... 0x7E).contains(byte) {
      handleCSI(final: byte)
      buffer.removeAll(keepingCapacity: true)
      state = .ground
    } else if buffer.count < Self.maxSequenceBytes {
      buffer.append(byte)
    } else {
      buffer.removeAll(keepingCapacity: true)
      state = .ground
    }
  }

  private mutating func handleCSI(final: UInt8) {
    if final == 0x70, buffer == [0x21] { // CSI ! p (DECSTR soft reset)
      level = 0
      return
    }
    guard final == 0x6D, buffer.first == 0x3E,
          let body = String(bytes: buffer.dropFirst(), encoding: .utf8)
    else { return }
    let parts = body.split(separator: ";", omittingEmptySubsequences: false)
    guard parts.first == "4" else { return }
    if parts.count == 1 {
      level = 0
    } else if parts.count == 2, let parsed = Int(parts[1]), (0 ... 2).contains(parsed) {
      level = parsed
    }
  }
}

extension MacTerminalSurface.KeyboardGrid {
  /// Sends Shift+Return / Shift+KeypadEnter as LF (or the active keyboard protocol when overridden by `LocalTerminal`).
  @objc func sendShiftEnter(_ event: NSEvent) -> Bool {
    guard !renderer.hasMarkedText(),
          let bytes = TerminalEditingKeys.shiftEnterBytes(for: event, kittyKeyboardActive: false)
    else { return false }
    onInput?(Data(bytes))
    return true
  }
}

extension LocalTerminal {
  override func sendShiftEnter(_ event: NSEvent) -> Bool {
    guard !renderer.hasMarkedText(),
          let bytes = TerminalEditingKeys.shiftEnterBytes(
            for: event,
            kittyKeyboardActive: !keyboardModes.kittyFlags.isEmpty,
            modifyOtherKeysLevel: modifyOtherKeys.level
          )
    else { return false }
    writeFromKeyboard(bytes)
    return true
  }
}
