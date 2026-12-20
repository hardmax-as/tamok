import SwiftUI
import UIKit

/// Renders an assistant reply with real Markdown structure: headings, inline formatting, safe `https`
/// links, lists, quotes, rules and fenced code blocks with syntax highlighting, a language badge,
/// horizontal scrolling and a one-tap Copy. A reply with no Markdown renders as plain text, exactly as before.
struct AssistantMarkdownView: View {
  let text: String

  var body: some View {
    let document = AssistantMarkdownCache.document(for: text)
    if document.isPlainParagraph {
      SelectableTextView(plain: text, style: .body, size: 17, weight: .regular, color: Palette.Token.ink.uiColor)
    } else {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
          AssistantMarkdownBlockView(block: block)
        }
        if document.truncated {
          Text("Long reply shortened for display.")
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
        }
      }
    }
  }
}

/// Parsed documents keyed by text, so scrolling a long transcript does not re-parse every row.
enum AssistantMarkdownCache {
  private static var documents: [String: AssistantMarkdown.Document] = [:]
  private static let capacity = 96

  static func document(for text: String) -> AssistantMarkdown.Document {
    if let cached = documents[text] {
      return cached
    }
    let document = AssistantMarkdown.parse(text)
    if documents.count >= capacity {
      documents.removeAll(keepingCapacity: true)
    }
    documents[text] = document
    return document
  }
}

private struct AssistantMarkdownBlockView: View {
  let block: AssistantMarkdown.Block
  @ScaledMetric(relativeTo: .body) private var bulletSize: CGFloat = 5
  @ScaledMetric(relativeTo: .body) private var bulletLift: CGFloat = 4

  var body: some View {
    switch block {
    case let .heading(level, text):
      SelectableTextView(
        markdown: text,
        style: headingStyle(level),
        size: headingSize(level),
        weight: level <= 2 ? .bold : .semibold,
        color: Palette.Token.ink.uiColor,
        isHeader: true
      )
      .padding(.top, level <= 2 ? 4 : 0)
    case let .paragraph(text):
      SelectableTextView(
        markdown: text,
        style: .body,
        size: 17,
        weight: .regular,
        color: Palette.Token.ink.uiColor
      )
    case let .list(items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            if item.marker == "•" {
              Circle()
                .fill(Palette.inkSecondary)
                .frame(width: bulletSize, height: bulletSize)
                .alignmentGuide(.firstTextBaseline) { [bulletLift] in $0[.bottom] + bulletLift }
                .accessibilityHidden(true)
            } else {
              Text(verbatim: item.marker)
                .font(.hanken(.body))
                .monospacedDigit()
                .foregroundStyle(Palette.inkSecondary)
            }
            SelectableTextView(
              markdown: item.text,
              style: .body,
              size: 17,
              weight: .regular,
              color: Palette.Token.ink.uiColor
            )
          }
          .padding(.leading, CGFloat(item.depth) * 16)
        }
      }
    case let .quote(text):
      HStack(alignment: .top, spacing: 10) {
        RoundedRectangle(cornerRadius: 1.5)
          .fill(Palette.inkTertiary)
          .frame(width: 3)
          .accessibilityHidden(true)
        SelectableTextView(
          markdown: text,
          style: .body,
          size: 17,
          weight: .regular,
          color: Palette.Token.inkSecondary.uiColor
        )
      }
      .fixedSize(horizontal: false, vertical: true)
    case let .code(language, code):
      AssistantCodeBlockView(language: language, code: code)
    case .rule:
      Rectangle()
        .fill(Palette.hairline)
        .frame(height: 1)
        .padding(.vertical, 2)
        .accessibilityHidden(true)
    }
  }

  private func headingStyle(_ level: Int) -> UIFont.TextStyle {
    switch level {
    case 1: .title3
    case 2: .headline
    default: .subheadline
    }
  }

  private func headingSize(_ level: Int) -> CGFloat {
    switch level {
    case 1: 20
    case 2: 17
    default: 15
    }
  }
}

/// A fenced code block: language badge, Copy button with "Copied" feedback, horizontally scrolling code.
struct AssistantCodeBlockView: View {
  let language: String?
  let code: String
  @State private var copied = false

  static func highlighted(_ code: String, language: String?) -> AttributedString {
    guard let highlighter = DiffHighlighter(language: language) else { return AttributedString(code) }
    var result = AttributedString()
    for (offset, line) in code.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      if offset > 0 {
        result += AttributedString("\n")
      }
      result += highlighter.attributed(String(line))
    }
    return result
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(verbatim: language ?? "code")
          .font(.mono(.caption2, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Palette.inkTertiary.opacity(0.18), in: .capsule)
        Spacer(minLength: 8)
        Button {
          UIPasteboard.general.string = code
          copied = true
        } label: {
          Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            .font(.hanken(.caption, weight: .medium))
            .foregroundStyle(copied ? Palette.working : Palette.inkSecondary)
            .frame(minHeight: 28)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied" : "Copy code")
        .accessibilityIdentifier("assistant-code-copy")
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      Rectangle().fill(Palette.hairline).frame(height: 1)
      ScrollView(.horizontal) {
        SelectableTextView(code: Self.highlighted(code, language: language))
          .padding(12)
      }
      .scrollIndicators(.hidden)
    }
    .background(Palette.card, in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.hairline))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: "Code block\(language.map { ", \($0)" } ?? "")"))
    .task(id: copied) {
      guard copied else { return }
      try? await Task.sleep(for: .seconds(1.5))
      copied = false
    }
  }
}
