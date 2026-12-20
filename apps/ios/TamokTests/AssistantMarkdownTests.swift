import Foundation
import SwiftUI
@testable import Tamok
import Testing
import UIKit

/// Markdown structure and code blocks in assistant chat replies: bounded parsing, only `https` links,
/// syntax-highlighted fences, and plain replies left exactly as plain text.
@Suite(.timeLimit(.minutes(5)))
struct AssistantMarkdownTests {
  @Test func parsesHeadingsParagraphsListsQuotesRulesAndCode() {
    let reply = """
    # Plan
    Some **bold** and *italic* with `code`.
    Second line.

    - first
    - second
      continued
    1. one
    2) two

    > quoted **note**
    ---
    ```swift
    let x = "y" // why
    ```
    """
    let blocks = AssistantMarkdown.parse(reply).blocks
    #expect(blocks.count == 6)
    guard case let .heading(level, title) = blocks[0] else {
      Issue.record("heading")
      return
    }
    #expect(level == 1)
    #expect(String(title.characters) == "Plan")

    guard case let .paragraph(paragraph) = blocks[1] else {
      Issue.record("paragraph")
      return
    }
    #expect(String(paragraph.characters) == "Some bold and italic with code.\nSecond line.")
    let intents = paragraph.runs.compactMap(\.inlinePresentationIntent)
    #expect(intents.contains(.stronglyEmphasized))
    #expect(intents.contains(.emphasized))
    #expect(intents.contains(.code))

    guard case let .list(bullets) = blocks[2] else {
      Issue.record("list")
      return
    }
    #expect(bullets.map(\.marker) == ["•", "•", "1.", "2."])
    #expect(String(bullets[1].text.characters) == "second continued")

    guard case let .quote(quote) = blocks[3] else {
      Issue.record("quote")
      return
    }
    #expect(String(quote.characters) == "quoted note")
    #expect(blocks[4] == .rule)
    #expect(blocks[5] == .code(language: "swift", code: "let x = \"y\" // why"))
  }

  @Test func onlyHTTPSLinksStayClickable() throws {
    let text = "[ok](https://example.com/a) [js](javascript:alert(1)) [file](file:///etc/passwd) "
      + "[plain](http://example.com) [app](tamok://pair) [creds](https://user:pw@example.com) ![img](https://x.y/i.png)"
    let attributed = AssistantMarkdown.inline(text)
    let links = attributed.runs.compactMap(\.link)
    #expect(links == [URL(string: "https://example.com/a")])
    #expect(attributed.runs.allSatisfy { $0.imageURL == nil })
    #expect(String(attributed.characters).contains("js"))
    #expect(try AssistantMarkdown.isSafeLink(#require(URL(string: "https://tamok.dev"))))
    #expect(try !AssistantMarkdown.isSafeLink(#require(URL(string: "javascript:alert(1)"))))
    #expect(try !AssistantMarkdown.isSafeLink(#require(URL(string: "https:///nohost"))))
  }

  @Test func plainRepliesStayPlainAndHugeRepliesAreCapped() {
    #expect(AssistantMarkdown.parse("Done. All 12 tests pass.").isPlainParagraph)
    #expect(AssistantMarkdown.parse("").isPlainParagraph)
    #expect(!AssistantMarkdown.parse("Use `swift test`.").isPlainParagraph)

    let huge = String(repeating: "word ", count: 20000)
    let capped = AssistantMarkdown.parse(huge)
    #expect(capped.truncated)

    let manyBlocks = (0 ..< 1000).map { "# Heading \($0)" }.joined(separator: "\n")
    let limited = AssistantMarkdown.parse(manyBlocks)
    #expect(limited.blocks.count == AssistantMarkdown.maxBlocks)
    #expect(limited.truncated)

    let longCode = "```\n" + (0 ..< 2000).map { "line \($0)" }.joined(separator: "\n") + "\n```\nafter"
    let code = AssistantMarkdown.parse(longCode)
    guard case let .code(language, body) = code.blocks.first else {
      Issue.record("code")
      return
    }
    #expect(language == nil)
    #expect(body.split(separator: "\n").count == AssistantMarkdown.maxCodeLines)
    #expect(code.blocks.count == 2, "parsing continues after the closing fence")
  }

  @Test func unterminatedFencesAndOddInputStayBounded() {
    let open = AssistantMarkdown.parse("```py\nprint(1)\n\nprint(2)")
    #expect(open.blocks == [.code(language: "py", code: "print(1)\n\nprint(2)")])
    let tilde = AssistantMarkdown.parse("~~~~ bash extra\necho hi\n~~~~")
    #expect(tilde.blocks == [.code(language: "bash", code: "echo hi")])
    #expect(AssistantMarkdown.language("<script>alert") == "scriptalert")
    #expect(AssistantMarkdown.parse("#hashtag only").isPlainParagraph, "a hash without a space is not a heading")
    #expect(AssistantMarkdown.parse("\u{1B}[31m\r\n\r\n").blocks.count == 1)
  }

  @Test func codeBlocksHighlightKnownLanguagesAndKeepTheText() {
    #expect(DiffHighlighter(language: "Swift") != nil)
    #expect(DiffHighlighter(language: "typescript") != nil)
    #expect(DiffHighlighter(language: "bash") != nil)
    #expect(DiffHighlighter(language: "zig") != nil)
    #expect(DiffHighlighter(language: "mermaid") == nil)
    #expect(DiffHighlighter(language: nil) == nil)

    let code = "let a = 1\n// note"
    let highlighted = AssistantCodeBlockView.highlighted(code, language: "swift")
    #expect(String(highlighted.characters) == code)
    #expect(highlighted.runs.contains { $0.foregroundColor != nil })
    let plain = AssistantCodeBlockView.highlighted(code, language: "unknown")
    #expect(plain.runs.allSatisfy { $0.foregroundColor == nil })
  }

  @Test @MainActor func rendersRichAndPlainRepliesAtLargeDynamicType() {
    let rich = "## Result\n- one\n```swift\nlet x = 1\n```"
    for text in [rich, "Plain reply."] {
      let host = UIHostingController(
        rootView: AssistantMarkdownView(text: text)
          .environment(\.dynamicTypeSize, .accessibility2)
          .frame(width: 360)
      )
      host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 800)
      host.view.layoutIfNeeded()
      #expect(host.sizeThatFits(in: CGSize(width: 360, height: 10000)).height > 0)
    }
    #expect(AssistantMarkdownCache.document(for: rich) == AssistantMarkdown.parse(rich))
  }
}
