import SwiftUI
import TamokProtocol

public struct SessionSearchResultRow: View {
  let hit: AgentSearchHit
  let query: String
  let selected: Bool
  @Environment(\.locale) private var locale
  let now: Date

  public init(hit: AgentSearchHit, query: String, selected: Bool, now: Date = .now) {
    self.hit = hit
    self.query = query
    self.selected = selected
    self.now = now
  }

  public var body: some View {
    let agent = AgentIdentity(program: hit.agent.rawValue)
    VStack(alignment: .leading, spacing: 5) {
      Text(verbatim: PlainText.preview(hit.title)).font(.headline).lineLimit(2)
      Text(Self.highlight(PlainText.preview(hit.snippet), query: query)).lineLimit(3)
      HStack {
        AgentMarkImage(mark: agent.mark).frame(width: 18, height: 18)
        Text(verbatim: agent.name)
        Text("\(max(0, hit.messageCount))\(hit.sampled ? "+" : "") messages")
        Spacer()
        Text(verbatim: age)
      }
      .font(.caption)
      .foregroundStyle(.primary.opacity(0.78))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10)
    .background(selected ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 9))
    .overlay(alignment: .leading) {
      if selected {
        Capsule().fill(.primary).frame(width: 3).padding(.vertical, 8)
      }
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var age: String {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.unitsStyle = .abbreviated
    return formatter.localizedString(for: hit.lastActivity, relativeTo: now)
  }

  static func highlight(_ text: String, query: String) -> AttributedString {
    let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !phrase.isEmpty else { return AttributedString(text) }
    // The host uses FTS token boundaries. A match may span punctuation or line breaks.
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let terms = text.range(of: phrase, options: options) == nil
      ? phrase.split { !$0.isLetter && !$0.isNumber }.map(String.init) : [phrase]
    var result = AttributedString(text)
    for term in Set(terms) {
      var remainder = text.startIndex ..< text.endIndex
      while let range = text.range(of: term, options: options, range: remainder), !range.isEmpty {
        if let start = AttributedString.Index(range.lowerBound, within: result),
           let end = AttributedString.Index(range.upperBound, within: result)
        {
          result[start ..< end].inlinePresentationIntent = .stronglyEmphasized
        }
        remainder = range.upperBound ..< text.endIndex
      }
    }
    return result
  }
}
