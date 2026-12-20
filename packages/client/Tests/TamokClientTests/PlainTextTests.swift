import Foundation
import TamokClient
import Testing

/// Parsing and large input construction need no UI actor; keep connection-test timers free to run.
@Suite(.timeLimit(.minutes(5)))
nonisolated struct PlainTextTests {
  @Test(arguments: [
    ("[CP-1327](https://linear.app/team/issue/CP-1327)", "CP-1327"),
    ("[nested **label**](https://example.invalid/a_(b))", "nested label"),
    ("***bold and italic*** and **outer *inner***", "bold and italic and outer inner"),
    ("`foo_bar` and ``a`b``", "foo_bar and a`b"),
    ("`Array<T>` and `<b>literal</b>`", "Array<T> and <b>literal</b>"),
    ("<https://example.invalid/path>", "https://example.invalid/path"),
    ("```swift\nlet x = 1\n```", "let x = 1"),
    ("# Heading\n\nA **paragraph**.", "Heading A paragraph."),
    ("## Release **2611281543**", "Release 2611281543"),
    ("<b>Hello</b> <img src=\"https://example.invalid/image\"> world", "Hello world"),
    ("![alt text](https://example.invalid/image.png)", "alt text"),
    ("a < b and x_y.swift #1327", "a < b and x_y.swift #1327"),
    ("  one\n\t two  ", "one two"),
    ("", ""),
  ])
  func stripsMarkdownWithoutChangingPlainText(source: String, expected: String) {
    #expect(PlainText.preview(source) == expected)
  }

  @Test func controlsAndTerminalEscapesAreInert() {
    let input = "\u{1B}]8;;https://example.invalid\u{7}hello\u{1B}]8;;\u{7}\u{0}\u{202E} world"
    #expect(PlainText.preview(input) == "hello world")
  }

  @Test func veryLongAndMalformedInputIsBounded() {
    for source in [
      String(repeating: "[**", count: 100_000),
      String(repeating: "🙂", count: 100_000),
      "a" + String(repeating: "\u{301}", count: 100_000),
      String(repeating: "x", count: 100_000) + "DO NOT REACH",
    ] {
      let result = PlainText.preview(source)
      #expect(result.utf8.count <= PlainText.maxOutputBytes)
      #expect(!result.contains("DO NOT REACH"))
    }
  }
}
