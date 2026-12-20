import Foundation
import TamokProtocol

/// Text and bytes every terminal adapter shares, so all of them pass the same conformance suite
/// (Tests/TamokHostTests/Conformance).
public enum TerminalText {
  static let pasteStart = "\u{1B}[200~"
  static let pasteEnd = "\u{1B}[201~"

  /// Composer text ready to paste, capped at `WireLimits.maxComposerCharacters`. The result is printable
  /// text plus line feed and tab: CR and CRLF become line feeds, and every other control character (C0,
  /// DEL and C1, including ESC and NUL) is dropped. Literal paste markers are removed whole first. Filtering
  /// happens in one pass over the scalars, so removing a character cannot join its neighbours into a
  /// sequence the terminal acts on. Intentional keys go through `bytes(for:)` instead.
  public static func pasteable(_ text: String) -> String {
    let unmarked = text.replacingOccurrences(of: pasteStart, with: "").replacingOccurrences(of: pasteEnd, with: "")
    var scalars = String.UnicodeScalarView()
    var afterReturn = false
    for scalar in unmarked.unicodeScalars {
      defer { afterReturn = scalar == "\r" }
      if scalar == "\r" {
        scalars.append("\n")
      } else if scalar != "\n" || !afterReturn, isComposerScalar(scalar) {
        scalars.append(scalar)
      }
    }
    return WireLimits.truncate(String(scalars), to: WireLimits.maxComposerCharacters)
  }

  /// The composer grammar: line feed, tab, or any scalar that is not a control character.
  static func isComposerScalar(_ scalar: Unicode.Scalar) -> Bool {
    scalar == "\n" || scalar == "\t" || scalar.properties.generalCategory != .control
  }

  public static func isPasteable(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy(isComposerScalar)
  }

  /// One bracketed paste of composer text, or nil when the final text breaks the composer grammar.
  public static func bracketed(_ text: String) -> String? {
    guard isPasteable(text) else { return nil }
    return pasteStart + text + pasteEnd
  }

  /// A captured screen as text of at most `maxBytes` UTF-8 bytes. A character cut by the cap is dropped
  /// (not replaced by U+FFFD, which is longer than the bytes it replaces).
  public static func screen(_ data: Data, maxBytes: Int = WireLimits.maxScreenBytes) -> String {
    var bytes = [UInt8](data.prefix(maxBytes))
    if let lead = bytes.lastIndex(where: { $0 & 0xC0 != 0x80 }), bytes.count - lead <= 4 {
      let first = bytes[lead]
      let needed = first >= 0xF0 ? 4 : first >= 0xE0 ? 3 : first >= 0xC0 ? 2 : 1
      if bytes.count - lead < needed {
        bytes.removeSubrange(lead...)
      }
    }
    let text = lossyUTF8(Data(bytes))
    guard text.utf8.count > maxBytes else { return text }
    // Invalid bytes inside the capture became U+FFFD; trim back under the cap at a scalar boundary.
    var count = 0
    var end = text.unicodeScalars.startIndex
    for index in text.unicodeScalars.indices {
      count += text.unicodeScalars[index].utf8.count
      guard count <= maxBytes else { break }
      end = text.unicodeScalars.index(after: index)
    }
    return String(text.unicodeScalars[..<end])
  }

  // The bytes a terminal program reads for each whitelisted key (legacy xterm encoding, normal cursor
  // mode). An exhaustive switch, so a new `TerminalKey` cannot ship without a mapping.
  // swiftlint:disable:next cyclomatic_complexity
  public static func bytes(for key: TerminalKey) -> String {
    switch key {
    case .enter: "\r"
    case .escape: "\u{1B}"
    case .tab: "\t"
    case .shiftTab: "\u{1B}[Z"
    case .up: "\u{1B}[A"
    case .down: "\u{1B}[B"
    case .right: "\u{1B}[C"
    case .left: "\u{1B}[D"
    case .ctrlC: "\u{03}"
    case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine: key.rawValue
    case .yes: "y"
    case .no: "n"
    case .backspace: "\u{7F}"
    case .ctrlA, .ctrlB, .ctrlD, .ctrlE, .ctrlF, .ctrlG, .ctrlH, .ctrlI, .ctrlJ, .ctrlK, .ctrlL, .ctrlM, .ctrlN,
         .ctrlO, .ctrlP, .ctrlQ, .ctrlR, .ctrlS, .ctrlT, .ctrlU, .ctrlV, .ctrlW, .ctrlX, .ctrlY, .ctrlZ:
      controlByte(key)
    }
  }

  /// Ctrl + letter is the letter's ASCII code with the top three bits cleared (Ctrl-R → 0x12).
  private static func controlByte(_ key: TerminalKey) -> String {
    guard let ascii = key.controlLetter?.asciiValue else { return "" }
    return String(UnicodeScalar(ascii & 0x1F))
  }
}
