#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

/// Pure parser for Google Antigravity (`agy`) TUI queued-message footers (`TAM-274`).
/// Verified on `agy@1.5.27` in `zmx` (`docs/versions/2026-12-08-antigravity-agy-sessions.md`):
///
///     ⣻  Generating...
///     ▸ First queued message
///     ▸ Second queued message... (alt+m to send immediately)
///     ────────────────────────────────────────────────────────
///     >
///     ────────────────────────────────────────────────────────
///       Press up to edit queued messages      auto · Gemini 4 ...
///
/// Untrusted input: strictly anchored between the live Braille spinner and the composer box rules so
/// arbitrary assistant or tool output printed in scrollback can never spoof a queued entry.
enum GeminiQueue {
  static let idPrefix = "gemini-queue:"
  /// Legacy xterm Alt+M (`ESC` + `m`, bytes `0x1B 0x6D`), verified on `agy@1.5.27` to dispatch queued
  /// messages immediately while active and act as a no-op when idle.
  static let sendNowBytes = "\u{1B}m"
  static let maxQueuedEntries = 8
  static let maxLineCharacters = 512
  static let scannedLines = 24
  private static let sendNowSuffix = "(alt+m to send immediately)"
  private static let minRuleLength = 16

  /// Extracts ordered queued preview strings from a plain visible screen capture, or `[]` when no
  /// live, dispatchable `agy` queue footer is present.
  static func parse(_ screen: String) -> [String] {
    let lines = screen
      .split(whereSeparator: \.isNewline)
      .map { String($0.prefix(maxLineCharacters)).trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .suffix(scannedLines)
    let rows = Array(lines)
    guard let topRule = composerTopRuleIndex(in: rows), topRule >= 2 else { return [] }

    let lastQueueIndex = topRule - 1
    let lastRow = rows[lastQueueIndex]
    guard !lastRow.hasPrefix("⎿"), !lastRow.contains("Sending to agent"), let lastMessage = parseRow(
      lastRow,
      requireSendNowSuffix: true
    ) else { return [] }

    var reversed: [String] = [lastMessage]
    var cursor = lastQueueIndex - 1
    while cursor >= 0, reversed.count < maxQueuedEntries {
      guard let message = parseRow(rows[cursor], requireSendNowSuffix: false) else { break }
      reversed.append(message)
      cursor -= 1
    }
    guard cursor >= 0, ScreenActivity.geminiSpinnerText(rows[cursor]) != nil else { return [] }
    return reversed.reversed()
  }

  /// Synthetic `.queued` transcript entries with deterministic IDs over `(index, previewText)` so
  /// `QueueReview` digests match across discovery and atomic `tag 22` send-now verification.
  static func entries(from messages: [String], timestamp: Date? = nil) -> [TranscriptEntry] {
    messages.enumerated().map { index, text in
      TranscriptEntry(
        id: entryID(index: index, text: text),
        role: .user,
        text: text,
        timestamp: timestamp,
        kind: .queued
      )
    }
  }

  /// Drops queued entries that have already been committed as trailing `USER_INPUT` rows in
  /// `transcript.jsonl` during the brief handoff before `agy` redraws its TUI footer.
  static func reconcile(queued: [TranscriptEntry], with committed: [TranscriptEntry]) -> [TranscriptEntry] {
    guard !queued.isEmpty else { return [] }
    var trailingUsers: [String] = []
    for entry in committed.reversed() {
      guard entry.role == .user else { break }
      trailingUsers.append(entry.text)
    }
    guard !trailingUsers.isEmpty else { return queued }
    return queued.filter { candidate in
      !trailingUsers.contains { committedText in matchesCommitted(preview: candidate.text, committed: committedText) }
    }
  }

  private static func composerTopRuleIndex(in rows: [String]) -> Int? {
    let bottomSearchStart = max(0, rows.count - 8)
    guard let bottomRule = (bottomSearchStart ..< rows.count).reversed().first(where: { isRule(rows[$0]) }),
          bottomRule + 1 < rows.count
    else { return nil }
    let footer = rows[(bottomRule + 1)...].joined(separator: " ")
    guard footer.contains("Press up to edit queued messages") || footer.contains("esc to cancel") else {
      return nil
    }
    let topSearchStart = max(0, bottomRule - 10)
    return (topSearchStart ..< bottomRule).reversed().first { isRule(rows[$0]) }
  }

  private static func isRule(_ line: String) -> Bool {
    line.count >= minRuleLength && line.allSatisfy { $0 == "─" }
  }

  private static func parseRow(_ line: String, requireSendNowSuffix: Bool) -> String? {
    guard line.hasPrefix("▸") else { return nil }
    var body = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    if body.lowercased().hasSuffix(sendNowSuffix) {
      body = String(body.dropLast(sendNowSuffix.count)).trimmingCharacters(in: .whitespaces)
    } else if requireSendNowSuffix {
      return nil
    }
    guard !body.isEmpty else { return nil }
    return WireLimits.truncate(body, to: WireLimits.maxTextCharacters)
  }

  private static func entryID(index: Int, text: String) -> String {
    let payload = "\(index)\u{0}\(text)"
    let digest = SHA256.hash(data: Data(payload.utf8))
    let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    return idPrefix + hex
  }

  private static func matchesCommitted(preview: String, committed: String) -> Bool {
    let normalizedCommitted = normalizeWords(committed)
    let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
    if normalizeWords(trimmed) == normalizedCommitted {
      return true
    }
    let stem: String
    if trimmed.hasSuffix("...") {
      stem = String(trimmed.dropLast(3))
    } else if trimmed.hasSuffix("…") {
      stem = String(trimmed.dropLast(1))
    } else {
      return false
    }
    let normalizedStem = normalizeWords(stem)
    guard normalizedStem.count >= 12 || normalizedStem.split(separator: " ").count >= 3 else { return false }
    return normalizedCommitted.hasPrefix(normalizedStem)
  }

  private static func normalizeWords(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
