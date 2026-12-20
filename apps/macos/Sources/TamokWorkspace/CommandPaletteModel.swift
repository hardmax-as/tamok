import Foundation

/// One selectable entry in the Workspace Command Palette (`⌘P` / `⇧⌘P`).
struct CommandPaletteItem: Identifiable {
  enum Kind: String, Sendable {
    case tab = "Tab"
    case folder = "Folder"
    case action = "Action"
  }

  let id: String
  let kind: Kind
  let title: String
  let subtitle: String
  let systemImage: String
  let shortcut: String?
  let keywords: [String]
  let perform: () -> Void
}

/// Pure fuzzy/substring scorer for instant Command Palette filtering.
nonisolated enum CommandPaletteMatcher {
  private struct ScoredItem {
    let item: CommandPaletteItem
    let score: Int
    let index: Int
  }

  static func filter(
    _ items: [CommandPaletteItem],
    query: String,
    recencyRanks: [String: Int] = [:]
  ) -> [CommandPaletteItem] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      guard !recencyRanks.isEmpty else { return items }
      return items.enumerated().sorted { lhs, rhs in
        let lRank = recencyRanks[lhs.element.id] ?? 0
        let rRank = recencyRanks[rhs.element.id] ?? 0
        if lRank != rRank {
          return lRank > rRank
        }
        return lhs.offset < rhs.offset
      }.map(\.element)
    }
    let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    guard !tokens.isEmpty else { return items }

    let scored: [ScoredItem] = items.enumerated().compactMap { index, item in
      guard let score = matchScore(item: item, tokens: tokens) else { return nil }
      let recencyBoost = min((recencyRanks[item.id] ?? 0) * 4, 60)
      return ScoredItem(item: item, score: score + recencyBoost, index: index)
    }
    return scored.sorted { lhs, rhs in
      if lhs.score != rhs.score {
        return lhs.score > rhs.score
      }
      return lhs.index < rhs.index
    }.map(\.item)
  }

  static func matchScore(item: CommandPaletteItem, tokens: [String]) -> Int? {
    let title = item.title.lowercased()
    let subtitle = item.subtitle.lowercased()
    let keywordText = item.keywords.joined(separator: " ").lowercased()
    var total = 0
    for token in tokens {
      guard let tokenScore = bestScore(token: token, title: title, subtitle: subtitle, keywords: keywordText) else {
        return nil
      }
      total += tokenScore
    }
    return total + kindBias(item.kind)
  }

  private static func bestScore(token: String, title: String, subtitle: String, keywords: String) -> Int? {
    if let titleScore = fieldScore(token: token, in: title, weight: 3) {
      return titleScore
    }
    if let subtitleScore = fieldScore(token: token, in: subtitle, weight: 2) {
      return subtitleScore
    }
    if let keywordScore = fieldScore(token: token, in: keywords, weight: 1) {
      return keywordScore
    }
    return nil
  }

  private static func fieldScore(token: String, in text: String, weight: Int) -> Int? {
    guard !text.isEmpty else { return nil }
    if text == token {
      return 120 * weight
    }
    if text.hasPrefix(token) {
      return 95 * weight
    }
    if let range = text.range(of: token) {
      let atWordStart = range.lowerBound == text.startIndex
        || !text[text.index(before: range.lowerBound)].isLetter
      return (atWordStart ? 75 : 55) * weight
    }
    if let fuzzy = fuzzySubsequenceScore(token: token, in: text) {
      return fuzzy * weight
    }
    return nil
  }

  private static func fuzzySubsequenceScore(token: String, in text: String) -> Int? {
    var searchIndex = text.startIndex
    var consecutive = 0
    var bonus = 0
    var previousMatch: String.Index?
    for ch in token {
      guard let found = text[searchIndex...].firstIndex(of: ch) else { return nil }
      if let previousMatch, text.index(after: previousMatch) == found {
        consecutive += 1
        bonus += 6 * consecutive
      } else {
        consecutive = 0
      }
      if found == text.startIndex || !text[text.index(before: found)].isLetter {
        bonus += 8
      }
      previousMatch = found
      searchIndex = text.index(after: found)
    }
    return 20 + min(bonus, 40)
  }

  private static func kindBias(_ kind: CommandPaletteItem.Kind) -> Int {
    switch kind {
    case .tab: 8
    case .folder: 4
    case .action: 0
    }
  }
}
