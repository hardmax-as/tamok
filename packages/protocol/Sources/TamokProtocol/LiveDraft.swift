import Foundation

/// Live typing (TAM-133): the composer's draft, mirrored into the terminal's input line while the user
/// edits it. Only Send presses Enter (`ClientFrame.submitLiveDraft`).
///
/// Each edit carries the whole draft, not a delta. The host remembers what it typed for the draft and types
/// only the difference (backspaces back to the first changed character, then the new text). A resent, late
/// or duplicated edit therefore cannot type anything twice, and the host refuses an edit whose `seq` is not
/// above the last one, whose `instance` is no longer the session's terminal, or whose draft it does not know.
public struct LiveDraft: Codable, Equatable, Sendable {
  /// One composer draft, from its first edit to Send. A new id starts with `seq` 1.
  public var id: UUID
  /// The terminal incarnation the draft is typed into (`SessionSummary.terminalInstance`).
  public var instance: UUID
  /// Increases by one with every edit of this draft.
  public var seq: UInt64
  /// The whole draft as the user sees it now.
  public var text: String

  public init(id: UUID, instance: UUID, seq: UInt64, text: String) {
    self.id = id
    self.instance = instance
    self.seq = seq
    self.text = text
  }
}

/// What one live edit does to the terminal input line: `deleteCount` backspaces, then `insert` typed as
/// plain characters. Never Enter, never a control character.
public struct LiveDraftEdit: Equatable, Sendable {
  public var deleteCount: Int
  public var insert: String

  public init(deleteCount: Int, insert: String) {
    self.deleteCount = deleteCount
    self.insert = insert
  }

  public var isEmpty: Bool {
    deleteCount == 0 && insert.isEmpty
  }
}

/// The rules both sides use to turn a draft into terminal input. The phone uses them to know when the host
/// has caught up; the host enforces them whatever the phone sends.
public enum LiveDraftText {
  /// The most characters a live draft keeps in the terminal input line.
  public static let maxMirroredCharacters = 2000
  /// The most characters one edit types. Agents treat a large burst of typed text as a paste and may fold it
  /// into a placeholder that one backspace removes, which would make the backspace count wrong.
  public static let maxInsertCharacters = 200

  /// The part of `text` the terminal shows: the longest prefix made only of characters that are one
  /// backspace each in every supported agent, capped at `maxMirroredCharacters`. It ends at the first line
  /// break (typing it would be Enter), control or format character, combining mark, or character outside the
  /// Basic Multilingual Plane (emoji). Send adds the rest.
  public static func mirrored(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    var count = 0
    for character in text {
      guard count < maxMirroredCharacters, character.unicodeScalars.count == 1,
            let scalar = character.unicodeScalars.first, isTypeable(scalar)
      else { break }
      scalars.append(scalar)
      count += 1
    }
    return String(scalars)
  }

  /// Whether the whole of `text` can be typed as a live draft.
  public static func isFullyMirrored(_ text: String) -> Bool {
    mirrored(text).unicodeScalars.elementsEqual(text.unicodeScalars)
  }

  /// One character that types as itself and deletes with one backspace: a printable, standalone scalar in the
  /// Basic Multilingual Plane. Excluded: controls (newline, tab, escape, DEL), format characters (joiners,
  /// bidirectional overrides), combining and spacing marks and other grapheme extenders, conjoining Hangul jamo,
  /// the one prepended letter in the BMP, surrogates, private use and unassigned code points.
  public static func isTypeable(_ scalar: Unicode.Scalar) -> Bool {
    let properties = scalar.properties
    guard scalar.value <= 0xFFFF, properties.isGraphemeBase, !properties.isGraphemeExtend else { return false }
    switch properties.generalCategory {
    case .spacingMark, .enclosingMark, .nonspacingMark, .format, .privateUse, .unassigned, .surrogate, .control,
         .lineSeparator, .paragraphSeparator:
      return false
    default:
      break
    }
    switch scalar.value {
    case 0x1100 ... 0x11FF, 0xA960 ... 0xA97F, 0xD7B0 ... 0xD7FF, 0x0D4E:
      return false
    default:
      return true
    }
  }

  /// The next step from what the terminal holds (`typed`) toward `target`: back to the first character that
  /// differs, then at most `maxInsert` characters of the rest. Compares Unicode scalars, not canonically
  /// equivalent characters, so the terminal ends up with exactly the target's scalars.
  public static func edit(from typed: String, toward target: String, maxInsert: Int = maxInsertCharacters)
    -> LiveDraftEdit
  {
    let have = Array(typed.unicodeScalars)
    let want = Array(target.unicodeScalars)
    var common = 0
    while common < have.count, common < want.count, have[common] == want[common] {
      common += 1
    }
    var insert = String.UnicodeScalarView()
    insert.append(contentsOf: want[common ..< min(want.count, common + max(0, maxInsert))])
    return LiveDraftEdit(deleteCount: have.count - common, insert: String(insert))
  }

  /// What the terminal holds after `edit` is applied to `typed`.
  public static func applying(_ edit: LiveDraftEdit, to typed: String) -> String {
    var scalars = Array(typed.unicodeScalars)
    scalars.removeLast(min(edit.deleteCount, scalars.count))
    var result = String.UnicodeScalarView()
    result.append(contentsOf: scalars)
    result.append(contentsOf: edit.insert.unicodeScalars)
    return String(result)
  }

  /// The terminal bytes for `edit`: one DEL per backspace, then the text.
  public static func bytes(for edit: LiveDraftEdit) -> String {
    String(repeating: "\u{7F}", count: edit.deleteCount) + edit.insert
  }
}

public extension SessionSummary {
  /// Whether live typing may type into this session now (TAM-133): it advertises `.liveDraft`, has a terminal
  /// instance, holds no prompt, and is in a state where typed text lands in the agent's input line. A session that
  /// needs a permission or an answer, or whose state is unknown, waits.
  var acceptsLiveDraft: Bool {
    guard capabilities.contains(.liveDraft), terminalInstance != nil, pendingPermission == nil else { return false }
    switch state {
    case .working, .idle, .done, .failed, .needsYou(reason: .input): return true
    case .needsYou, .unknown: return false
    }
  }
}

public extension SessionCapabilities {
  /// Mirror drafts only for supported agent input lines on writable terminals (TAM-133, LiveDraft.swift).
  static let liveDraft = SessionCapabilities(rawValue: 1 << 7)
}
