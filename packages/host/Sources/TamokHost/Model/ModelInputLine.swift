import Foundation
import TamokProtocol

/// What an agent's input line holds, read from the screen captured just before a `/model` or `/effort` command.
/// A slash command works only at the start of an empty input line; behind a draft it is sent as a message.
/// Verified on Claude Code 2.1.353 and Codex 0.173.0 (`Fixtures/real/screens/*-input-*.txt`):
///
///     ─────────────────────────── My session name ─      › Ask Codex to do anything
///     ❯ Try "fix typecheck errors"
///     ─────────────────────────────────────────────        GPT-6.2-Sol medium · ~/dev/app
///
/// Both draw the hint of an empty input line entirely in faint text (SGR 2) and typed text without it. Draft rows
/// after the first are indented, so only the composer's own rules and prompt glyph start at the first column.
enum ModelInputLine: Equatable {
  case empty
  case text
  /// A turn is running: Claude Code's live status line ("✶ Tinkering… (1s · esc to interrupt)") shows around the
  /// composer. Background shells alone do not show it (`… · 2 shells still running` has no "…" verb).
  case working
  /// The composer was not found: an unfamiliar layout, another input mode, or a screen cut at the size cap.
  case unknown

  private static let minRuleLength = 16
  /// Rows above the composer's top rule searched for a live status line, and footer rows for the interrupt hint.
  private static let maxStatusDistance = 12
  private static let maxFooterRows = 3

  /// Throws unless the input line is known to be empty. Agents without a verified layout are not checked.
  /// - Parameter sentInput: whether this request already typed something (the Esc of an interrupt).
  static func requireEmpty(_ screen: String?, agent: String, sentInput: Bool) throws {
    guard ["claude", "codex"].contains(agent) else { return }
    let message: String
    switch screen.map({ read($0, agent: agent) }) ?? .unknown {
    case .empty: return
    case .text: message = "The terminal's input line has text in it. Clear it, then switch again."
    case .working: message = "The agent is still working on a turn. Wait for it to finish before switching."
    case .unknown:
      message = "Tamok could not confirm that the input line is empty. Switch in the terminal with /model."
    }
    throw WireError(code: .refused, message: message, noSessionInput: !sentInput)
  }

  /// The screen still draws the turn, as opposed to a draft or a layout Tamok cannot read (which does not change).
  static func isTransient(_ screen: String?, agent: String) -> Bool {
    guard ["claude", "codex"].contains(agent), let screen else { return false }
    return read(screen, agent: agent) == .working
  }

  static func read(_ vt: String, agent: String) -> Self {
    guard vt.utf8.count < WireLimits.maxScreenBytes else { return .unknown }
    let rows = Row.parse(vt)
    return switch agent {
    case "claude": claude(rows)
    // A capture without styles (cmux) cannot tell Codex's hint from a draft.
    case "codex": vt.contains("\u{1B}[") ? codex(rows) : .unknown
    default: .unknown
    }
  }

  private static func claude(_ rows: [Row]) -> Self {
    guard let bottom = rows.lastIndex(where: { isRule($0.text) && $0.text.allSatisfy { $0 == "─" } }),
          let prompt = rows[..<bottom].lastIndex(where: \.startsAtFirstColumn),
          rows[prompt].text.hasPrefix("❯"), prompt > 0, isRule(rows[prompt - 1].text) else { return .unknown }
    // The live status line sits just above the composer (a task list can push it up), the interrupt hint below it.
    let above = rows[max(0, prompt - 1 - maxStatusDistance) ..< prompt - 1]
    let below = rows[(bottom + 1)...].prefix(maxFooterRows)
    if above.contains(where: { isSpinnerLine($0.text) }) || below
      .contains(where: { $0.text.contains("esc to interrupt") })
    {
      return .working
    }
    let composer = rows[prompt ..< bottom]
    if composer.contains(where: \.hasTypedText) {
      return .text
    }
    // An empty composer is one row, or a wrapped hint. More blank rows are a draft of line breaks.
    return composer.count == 1 || rows[prompt].hasHint ? .empty : .text
  }

  /// Codex has no rules around its composer, but it shows the hint exactly while the composer is empty.
  private static func codex(_ rows: [Row]) -> Self {
    guard let prompt = rows.last(where: \.startsAtFirstColumn), prompt.text.hasPrefix("›") else { return .unknown }
    return prompt.hasHint && !prompt.hasTypedText ? .empty : .text
  }

  /// Claude Code's live status line ("✳ Hullaballooing… (6s · ↓ 86 tokens)", "* Thinking… (esc to interrupt)"), read
  /// as the inbox does (`ScreenDialog.isActivity`). A reply ("⏺ Still running…") or a list bullet is not one.
  private static func isSpinnerLine(_ text: String) -> Bool {
    !text.hasPrefix("⏺") && !text.hasPrefix("•") && ScreenDialog.isActivity(text)
  }

  /// A full-width rule from the first column. The top one can carry the session's name near its right end.
  private static func isRule(_ text: String) -> Bool {
    text.count >= minRuleLength && text.first == "─" && text.last == "─"
  }
}

extension ModelInputLine {
  /// One screen row without its escape sequences.
  private struct Row {
    /// Without trailing blanks.
    var text = ""
    /// Faint text after the row's first character.
    var hasHint = false
    /// Any other text after the row's first character.
    var hasTypedText = false

    var startsAtFirstColumn: Bool {
      text.first.map { !$0.isWhitespace } ?? false
    }

    static func parse(_ vt: String) -> [Row] {
      var rows: [Row] = []
      var row = Row()
      var blanks = ""
      var isFaint = false
      let scalars = Array(vt.unicodeScalars)
      var index = 0
      while index < scalars.count {
        let scalar = scalars[index]
        if scalar == "\u{1B}" {
          let escape = Escape(scalars, at: index)
          index = escape.end
          if escape.final == "m" {
            isFaint = escape.faint(after: isFaint)
          } else if escape.final == "C" {
            // Blank cells can be captured as a cursor move.
            blanks += String(repeating: " ", count: min(max(Int(escape.parameters) ?? 1, 1), 1000))
          }
          continue
        }
        index += 1
        if scalar == "\n" {
          rows.append(row)
          row = Row()
          blanks = ""
        } else if scalar.properties.isWhitespace {
          blanks.unicodeScalars.append(scalar)
        } else if scalar.properties.generalCategory != .control {
          if !row.text.isEmpty || !blanks.isEmpty {
            row.hasHint = row.hasHint || isFaint
            row.hasTypedText = row.hasTypedText || !isFaint
          }
          row.text += blanks
          row.text.unicodeScalars.append(scalar)
          blanks = ""
        }
      }
      return rows + [row]
    }
  }

  /// One escape sequence. An unfinished one ends with the screen.
  private struct Escape {
    /// The final character of a CSI sequence; nil for every other kind.
    var final: Unicode.Scalar?
    var parameters = ""
    /// The index of the first scalar after the sequence.
    var end = 0

    init(_ scalars: [Unicode.Scalar], at start: Int) {
      var index = start + 1
      defer { end = min(index + 1, scalars.count) }
      guard index < scalars.count else { return }
      switch scalars[index] {
      case "[":
        index += 1
        while index < scalars.count, !("@" ... "~").contains(scalars[index]) {
          parameters.unicodeScalars.append(scalars[index])
          index += 1
        }
        final = index < scalars.count ? scalars[index] : nil
      case "]":
        // OSC (a hyperlink or title) runs to BEL or ESC \.
        while index < scalars.count, scalars[index] != "\u{07}" {
          if scalars[index] == "\u{1B}" {
            index += 1
            break
          }
          index += 1
        }
      default:
        while index < scalars.count, (" " ... "/").contains(scalars[index]) {
          index += 1
        }
      }
    }

    /// Applies an SGR sequence. The arguments of an extended colour (`38;5;2`) are not attributes.
    func faint(after current: Bool) -> Bool {
      var isFaint = current
      var codes = parameters.split(separator: ";", omittingEmptySubsequences: false)[...]
      while let code = codes.popFirst() {
        switch code {
        case "", "0", "00", "22": isFaint = false
        case "2", "02": isFaint = true
        case "38", "48", "58": codes = codes.dropFirst(codes.first == "5" ? 2 : codes.first == "2" ? 4 : 0)
        default: break
        }
      }
      return isFaint
    }
  }
}
