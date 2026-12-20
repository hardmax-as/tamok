import Foundation
import Synchronization
import TamokProtocol

/// The agent's own status line on the terminal screen, the fallback for the row's activity line when no
/// hook or transcript says what it does (TAM-16). Scraping: isolated here and tested on real screens
/// (`Fixtures/real/screens`). Extracts the active status line from a terminal snapshot.
///
/// - Claude: "✶ Tinkering… (1s · thinking with high effort)" → "Tinkering… · 1s · thinking with high effort".
///   The finished-turn line "✻ Churned for 13s · done 9:30 AM" has no "…" and is not a status.
/// - Codex: "• Working (3h 38m 30s • esc to interrupt) · 4 background terminals running · /ps to view"
///   → "Working · 3h 38m 30s · 4 background terminals running". History lines ("• Ran …") have no
///   elapsed time and are skipped.
public enum ScreenActivity {
  static let scannedLines = 25
  static let maxLineCharacters = 400

  /// Compiled once: a regex literal in a function body is compiled again on every call, and these run
  /// for every scanned line of every agent screen on each discovery pass. `Regex` is not Sendable, so
  /// each shared instance sits behind a lock.
  private static let codexWorkingPattern =
    Mutex(/^([•◦]) (Working|Waiting for background terminal) \(\d[\dhms ]* [•·] esc to interrupt\)/)
  private static let geminiWorkingPattern =
    Mutex(/^\s*([⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏⣾⣽⣻⢿⡿⣟⣯⣷])\s+(\S.{0,120}(?:\.{3}|…))/)
  private static let statusPattern =
    Mutex(
      // swiftlint:disable:next line_length
      #/^\s*([·✢✳✶✻✽✺✹*•◦⏺])\s+([^\s(][^()]{0,60}?…|Working|Waiting for background terminal|Thinking|Running[^()]{0,40})\s*(?:\((.{0,160}?)\))?(.*)$/#
    )
  private static let elapsedPattern = Mutex(/\d+[hms]\b/)
  private static let innerSeparator = Mutex(/\s[·•]\s/)
  private static let restSeparator = Mutex(/\s·\s/)

  private struct Status {
    var glyph: String
    var verb: String
    var inner: String
    var rest: String
  }

  public static func statusLine(_ screen: String) -> String? {
    let lines = screen.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).suffix(scannedLines)
    for raw in lines.reversed() {
      if let line = parse(String(raw.prefix(maxLineCharacters))) {
        return line
      }
    }
    return nil
  }

  /// Only Codex's live interrupt control can establish working state when the rollout gives no state.
  static func codexWorkingLine(_ screen: String) -> String? {
    let rows = screen.split(whereSeparator: \.isNewline).suffix(scannedLines)
    // Only the current footer, above the composer. Stop at an intervening history or answer row.
    let footer = rows.lastIndex { $0.hasPrefix("›") }.map { rows[..<$0] } ?? rows[...]
    for row in footer.reversed() {
      let line = String(row.prefix(maxLineCharacters))
      if codexWorkingPattern.withLock({ line.firstMatch(of: $0) != nil }) {
        return parse(String(line))
      }
      if !line.hasPrefix("  "), !line.allSatisfy(\.isWhitespace) {
        break
      }
    }
    return nil
  }

  /// Antigravity (`agy`) Braille spinner status line above the horizontal composer rule (`⣻  Running command...`).
  static func geminiWorkingLine(_ screen: String) -> String? {
    let rows = Array(screen.split(whereSeparator: \.isNewline).suffix(scannedLines))
    var cut = rows.count
    for index in rows.indices.reversed().prefix(12) where rows[index].contains("────") {
      cut = index
    }
    for row in rows[..<cut].reversed() {
      let line = String(row.prefix(maxLineCharacters))
      if let text = geminiSpinnerText(line) {
        return ActivityLine.cap(text)
      }
    }
    return nil
  }

  static func geminiSpinnerText(_ line: String) -> String? {
    geminiWorkingPattern.withLock { pattern in
      guard let match = line.wholeMatch(of: pattern) else { return nil }
      let text = String(match.2).trimmingCharacters(in: .whitespaces)
      return text.isEmpty ? nil : text
    }
  }

  static func parse(_ line: String) -> String? {
    if let gemini = geminiSpinnerText(line) {
      return ActivityLine.cap(gemini)
    }
    guard let status = statusPattern.withLock({ pattern -> Status? in
      guard let match = line.wholeMatch(of: pattern) else { return nil }
      return Status(
        glyph: String(match.1), verb: String(match.2).trimmingCharacters(in: .whitespaces),
        inner: match.3.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "", rest: String(match.4)
      )
    }) else { return nil }
    let (glyph, verb, inner, rest) = (status.glyph, status.verb, status.inner, status.rest)
    // Codex history ("• Ran …") carries no elapsed time; the live status line does.
    if glyph == "•" || glyph == "◦", elapsedPattern.withLock({ inner.firstMatch(of: $0) == nil }) {
      return nil
    }
    if inner.isEmpty, !verb.contains("…") {
      return nil
    }
    var parts = innerSeparator.withLock { pattern in inner.split(separator: pattern).map(String.init) }
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.contains("esc to interrupt") }
    for piece in restSeparator.withLock({ pattern in rest.split(separator: pattern).map(String.init) }) {
      let text = piece.trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
      guard !text.isEmpty, !text.hasPrefix("/"), !text.contains("to view"), !text.contains("to close") else {
        continue
      }
      parts.append(text)
    }
    return ActivityLine.cap(([verb] + parts).joined(separator: " · "))
  }
}
