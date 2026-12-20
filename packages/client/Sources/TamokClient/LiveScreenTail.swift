import Foundation

/// The live card's content (TAM-16): the last lines of a session's screen above the agent's prompt, and
/// the agent's activity line ("Cogitating… (2m 3s · ↓ 1.2k tokens)").
///
/// Claude Code writes only finished messages to its transcript, so while it works the screen is the only
/// live source. This is screen scraping (docs/CLAUDE.md, non-negotiable 4): the screen is untrusted, the
/// result is plain text for `Text(verbatim:)`, and every line is capped. Layout rules follow the live
/// prototype's `tailFrom`, checked against Claude Code 2.1 and Codex 0.169 screens on 2026-11-28:
/// - the prompt area starts at the first rule or box edge (`────`, `╭─`, `╰─`) among the last 12 rows;
/// - Claude's activity line is a spinner glyph, a verb ending in "…" and a "(" with details; Codex's is
///   "• Working (…)";
/// - "Tip:" lines and blank rows are dropped.
public nonisolated struct LiveScreenTail: Equatable, Sendable {
  public static let defaultMaxLines = 10
  public static let maxLineCharacters = 200
  /// Rows at the bottom searched for the start of the prompt area.
  static let promptWindow = 12
  /// Rows considered at all; a screen is at most a few hundred rows.
  static let maxRows = 400

  /// The agent's activity line without its spinner glyph, when one is on screen.
  public let activity: String?
  /// At most `maxLines` non-blank rows above the prompt area, oldest first, right-trimmed and capped.
  public let lines: [String]

  public init(vt: String, maxLines: Int = LiveScreenTail.defaultMaxLines) {
    let rows = VTSanitizer.plainText(vt)
      .split(separator: "\n", omittingEmptySubsequences: false)
      .suffix(Self.maxRows)
      .map { Self.trimTrailing(String($0)) }
    var cut = rows.count
    for index in rows.indices.reversed().prefix(Self.promptWindow) where Self.isPromptEdge(rows[index]) {
      cut = index
    }
    var activity: String?
    var kept: [String] = []
    for row in rows[..<cut] where !row.allSatisfy(\.isWhitespace) && !Self.isTip(row) {
      if let found = Self.activityText(row) {
        activity = String(found.prefix(Self.maxLineCharacters))
      } else {
        kept.append(String(row.prefix(Self.maxLineCharacters)))
      }
    }
    self.activity = activity
    lines = Array(kept.suffix(max(0, maxLines)))
  }

  static func isPromptEdge(_ row: String) -> Bool {
    row.firstMatch(of: /^\s*[─━╭╰]{6,}/) != nil || row.firstMatch(of: /^\s*[╭╰][─━]/) != nil
  }

  static func isTip(_ row: String) -> Bool {
    row.firstMatch(of: /^\s*[⎿└]?\s*Tip:/) != nil
  }

  /// "✻ Cogitating… (2m 3s)" → "Cogitating… (2m 3s)"; "• Working (12s • esc to interrupt)" → "Working (…)";
  /// "⣻  Running command..." → "Running command...".
  static func activityText(_ row: String) -> String? {
    if let match = row.firstMatch(of: /^\s*[·✢✳✶✻✽✺✹*]\s+(\S.*…\s*\(.*)$/) {
      return String(match.1)
    }
    if let match = row.firstMatch(of: /^\s*•\s+(Working\s*\(.*)$/) {
      return String(match.1)
    }
    if let match = row.firstMatch(of: /^\s*[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏⣾⣽⣻⢿⡿⣟⣯⣷]\s+(\S.*(?:\.{3}|…))$/) {
      return String(match.1)
    }
    return nil
  }

  private static func trimTrailing(_ row: String) -> String {
    var row = row
    while let last = row.last, last.isWhitespace {
      row.removeLast()
    }
    return row
  }
}
