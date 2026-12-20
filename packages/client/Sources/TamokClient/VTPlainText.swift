import Foundation

public nonisolated extension VTSanitizer {
  /// The text of a VT screen with every escape sequence and control character removed, lines split
  /// on CR LF or LF. Used where no terminal emulator renders the screen (fallback viewer, accessibility).
  static func plainText(_ input: String) -> String {
    var output = String.UnicodeScalarView()
    var scanner = Scanner(Array(input.unicodeScalars))
    while let scalar = scanner.next() {
      switch scalar.value {
      case 0x1B:
        skipEscape(&scanner, output: &output)
      case 0x90, 0x98, 0x9D, 0x9E, 0x9F:
        scanner.skipString()
      case 0x9B:
        skipCSI(&scanner, output: &output)
      case 0x0A, 0x09:
        output.append(scalar)
      case 0x0D:
        if scanner.peek() != "\n" {
          output.append("\n")
        }
      case 0x00 ..< 0x20, 0x7F ..< 0xA0:
        continue
      default:
        output.append(scalar)
      }
    }
    return String(output)
  }

  private static func skipEscape(_ scanner: inout Scanner, output: inout String.UnicodeScalarView) {
    guard let next = scanner.next() else {
      return
    }
    switch next {
    case "]", "P", "_", "^", "X":
      scanner.skipString()
    case "[":
      skipCSI(&scanner, output: &output)
    case "(", ")", "*", "+", "#", " ", "%":
      // Charset designation and similar: one more byte.
      _ = scanner.next()
    default:
      return
    }
  }

  private static func skipCSI(_ scanner: inout Scanner, output: inout String.UnicodeScalarView) {
    var count = 0
    var hasDigits = false
    var digitsOnly = true
    while let scalar = scanner.next() {
      if (0x40 ... 0x7E).contains(scalar.value) {
        // Ghostty VT snapshots emit CSI CUF (`ESC[1C`, `ESC[NC`) for blank cells between styled runs.
        if scalar.value == 0x43, digitsOnly {
          let spaces = min(hasDigits ? count : 1, 16)
          for _ in 0 ..< spaces {
            output.append(" ")
          }
        }
        return
      }
      guard (0x20 ... 0x3F).contains(scalar.value) else {
        return
      }
      if (0x30 ... 0x39).contains(scalar.value), digitsOnly {
        hasDigits = true
        count = min(count * 10 + Int(scalar.value - 0x30), 64)
      } else {
        digitsOnly = false
      }
    }
  }
}
