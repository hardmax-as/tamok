import Foundation

/// Removes the parts of a VT byte stream that a read-only phone viewer must never act on, before the
/// terminal emulator (SwiftTerm) sees it. Screens are untrusted input (docs/CLAUDE.md, non-negotiable 3).
///
/// Removed, with their payload:
/// - every OSC string (`ESC ]` … `BEL` or `ESC \`), which covers OSC 8 hyperlinks, OSC 52 clipboard
///   writes, OSC 0/1/2 window and icon titles, OSC 7 working directory, OSC 4/10/11 palette queries
///   and OSC 9/777 notifications;
/// - DCS (`ESC P`), APC (`ESC _`, Kitty graphics), PM (`ESC ^`) and SOS (`ESC X`) strings: sixel,
///   tmux passthrough, terminfo queries;
/// - the 8-bit C1 forms of the same introducers (U+0090, U+0098, U+009D, U+009E, U+009F);
/// - CSI `… t` window manipulation and `CSI ? 3 h/l` (DECCOLM), which would resize the emulator away
///   from the host's columns.
///
/// Kept: text, SGR colours and attributes, cursor movement, erase and scroll sequences.
/// An unterminated string at the end is dropped. The output never grows.
public nonisolated enum VTSanitizer {
  public static func sanitize(_ input: String) -> String {
    var output = String.UnicodeScalarView()
    output.reserveCapacity(input.unicodeScalars.count)
    var scanner = Scanner(Array(input.unicodeScalars))
    while let scalar = scanner.next() {
      switch scalar.value {
      case 0x1B:
        handleEscape(&scanner, into: &output)
      case 0x90, 0x98, 0x9D, 0x9E, 0x9F:
        scanner.skipString()
      case 0x9B:
        // 8-bit CSI: rewrite as 7-bit so one code path filters it.
        copyCSI(&scanner, into: &output)
      default:
        output.append(scalar)
      }
    }
    return String(output)
  }

  private static func handleEscape(_ scanner: inout Scanner, into output: inout String.UnicodeScalarView) {
    guard let next = scanner.peek() else {
      return
    }
    switch next {
    case "]", "P", "_", "^", "X":
      scanner.advance()
      scanner.skipString()
    case "[":
      scanner.advance()
      copyCSI(&scanner, into: &output)
    default:
      output.append("\u{1B}")
    }
  }

  /// Reads a CSI sequence after its introducer and appends it unless it is filtered.
  private static func copyCSI(_ scanner: inout Scanner, into output: inout String.UnicodeScalarView) {
    var body = String.UnicodeScalarView()
    while let scalar = scanner.next() {
      body.append(scalar)
      // Final bytes are 0x40–0x7E; parameters and intermediates are 0x20–0x3F.
      if (0x40 ... 0x7E).contains(scalar.value) {
        let text = String(body)
        if isFiltered(csi: text) {
          return
        }
        output.append("\u{1B}")
        output.append("[")
        output.append(contentsOf: body)
        return
      }
      if !(0x20 ... 0x3F).contains(scalar.value) {
        // Malformed: drop the partial sequence and keep the stray character.
        output.append(scalar)
        return
      }
    }
  }

  static func isFiltered(csi body: String) -> Bool {
    if body.hasSuffix("t") {
      return true
    }
    if body.hasPrefix("?"), body.hasSuffix("h") || body.hasSuffix("l") {
      let modes = body.dropFirst().dropLast().split(separator: ";")
      return modes.contains("3")
    }
    return false
  }

  struct Scanner {
    private let scalars: [Unicode.Scalar]
    private var index = 0

    init(_ scalars: [Unicode.Scalar]) {
      self.scalars = scalars
    }

    mutating func next() -> Unicode.Scalar? {
      guard index < scalars.count else {
        return nil
      }
      defer { index += 1 }
      return scalars[index]
    }

    func peek() -> Unicode.Scalar? {
      index < scalars.count ? scalars[index] : nil
    }

    mutating func advance() {
      index += 1
    }

    /// Skips a control string up to and including BEL, `ESC \` or the 8-bit ST (U+009C).
    mutating func skipString() {
      while let scalar = next() {
        switch scalar.value {
        case 0x07, 0x9C:
          return
        case 0x1B where peek() == "\\":
          advance()
          return
        default:
          continue
        }
      }
    }
  }
}
