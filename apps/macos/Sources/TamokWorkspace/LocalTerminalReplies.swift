import Foundation

/// The emulator replies a local terminal sends back to its program (design decision, 2026-12-06).
///
/// SwiftTerm answers terminal queries it parses in the program's output. Only the forms below go back to the PTY:
/// device attributes, status and cursor reports, mode reports, the keyboard-protocol flags, size reports, the
/// terminal's colours, its name and version, and its capability strings. Each carries terminal state, never text a
/// program chose. Everything else is dropped: title reports, clipboard reads, the screen checksum, capability
/// reports, mouse reports and any reply in 8-bit controls. The replies to one output chunk are capped.
enum LocalTerminalReplies {
  /// At most this many reply bytes for one chunk of output. Whole replies only, in order.
  static let maxBytesPerOutput = 1024
  /// No allowed reply comes near this; a longer one is dropped whatever its form.
  static let maxReplyBytes = 160

  static func allowed(_ replies: [Data]) -> Data {
    var bytes = Data()
    for reply in replies where isEmulatorReply(reply) {
      guard bytes.count + reply.count <= maxBytesPerOutput else { break }
      bytes.append(reply)
    }
    return bytes
  }

  static func isEmulatorReply(_ reply: Data) -> Bool {
    guard reply.count <= maxReplyBytes, reply.allSatisfy({ $0 < 0x80 }),
          let text = String(data: reply, encoding: .ascii)
    else { return false }
    return forms.contains { text.wholeMatch(of: $0) != nil }
  }

  private static let forms: [Regex<Substring>] = [
    // Primary and secondary device attributes, device status, cursor position, keyboard-protocol flags. zmx 0.8.1
    // answers device attributes itself only while no viewer is attached, so each query still gets one reply.
    #/\x1B\[[?>]?[0-9;]*[cnRu]/#,
    // A mode's state (DECRQM).
    #/\x1B\[\??[0-9]+;[0-9]\$y/#,
    // Text-area, cell and screen sizes in pixels or cells, and the in-band size report.
    #/\x1B\[(?:4|5|6|8|9|48)(?:;[0-9]+){1,4}t/#,
    // A palette, foreground, background or cursor colour.
    #/\x1B\](?:4;[0-9]{1,3}|10|11|12);rgb:[0-9a-fA-F]{1,4}\/[0-9a-fA-F]{1,4}\/[0-9a-fA-F]{1,4}(?:\x07|\x1B\\)/#,
    // The terminal's name and version (XTVERSION).
    #/\x1BP>\|[ -~]{1,80}\x1B\\/#,
    // Terminal capability strings (XTGETTCAP), hex-encoded.
    #/\x1BP[01]\+r[0-9A-Fa-f=;]*\x1B\\/#,
    // A setting's current value (DECRQSS): numbers and the setting's final characters.
    #/\x1BP[01]\$r[0-9;:" a-zA-Z]*\x1B\\/#,
  ]
}
