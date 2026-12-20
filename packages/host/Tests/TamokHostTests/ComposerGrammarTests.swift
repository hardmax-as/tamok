import Foundation
@testable import TamokHost
import Testing

/// SplitMix64 with a fixed seed, so every run checks the same generated inputs.
private struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }

  mutating func text(from fragments: [String], upTo count: Int) -> String {
    (0 ..< Int.random(in: 0 ... count, using: &self)).map { _ in
      fragments[Int.random(in: 0 ..< fragments.count, using: &self)]
    }.joined()
  }
}

@Suite(.timeLimit(.minutes(5)))
struct ComposerGrammarTests {
  /// Controls, partial and whole paste markers, line endings, and ordinary text with combining marks
  /// and emoji sequences. Joined in any order.
  static let fragments = [
    "\u{1B}", "[", "2", "0", "1", "~", "\u{1B}[200~", "\u{1B}[201~", "\0", "\r", "\n", "\r\n", "\t", "\u{7F}",
    "\u{07}", "\u{08}", "\u{03}", "\u{85}", "\u{9B}", "\u{9D}", "a", " ", "é", "e\u{301}", "✳", "👍🏽",
    "👩\u{200D}💻", "\u{2028}", "line",
  ]
  static let ordinary = ["a", " ", "é", "e\u{301}", "✳", "👍🏽", "👩\u{200D}💻", "\n", "\t", "line", "[201~"]

  @Test func pasteOutputIsPrintableTextWithLineFeedsAndTabs() {
    var random = SeededGenerator(state: 0x7A3)
    for _ in 0 ..< 2000 {
      let input = random.text(from: Self.fragments, upTo: 24)
      let clean = TerminalText.pasteable(input)
      let grammar = clean.unicodeScalars.allSatisfy {
        $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
      }
      #expect(grammar, "\(input.debugDescription)")
      #expect(TerminalText.pasteable(clean) == clean)
      let chunks = ZmxParsers.textChunks(input)
      if clean.isEmpty {
        #expect(chunks.isEmpty)
      } else {
        #expect(chunks == ["\u{1B}[200~" + clean + "\u{1B}[201~", "\r"])
        // Only the two framing escapes remain, so nothing inside can end the paste early.
        #expect(chunks[0].unicodeScalars.count(where: { $0 == "\u{1B}" }) == 2)
      }
    }
  }

  @Test func ordinaryMultiLineTextPassesUnchanged() {
    var random = SeededGenerator(state: 0x51)
    for _ in 0 ..< 500 {
      let input = random.text(from: Self.ordinary, upTo: 24)
      #expect(TerminalText.pasteable(input) == input)
    }
    #expect(ZmxParsers.textChunks("first line\nsecond\tline") == [
      "\u{1B}[200~first line\nsecond\tline\u{1B}[201~", "\r",
    ])
  }

  @Test func removedCharactersCannotRebuildATerminator() {
    #expect(TerminalText.pasteable("a\u{1B}[20\u{0}1~b") == "a[201~b")
    #expect(TerminalText.pasteable("\u{1B}\u{1B}[201~[201~") == "[201~")
    #expect(TerminalText.pasteable("\u{9B}201~ x\u{7F}") == "201~ x")
    #expect(TerminalText.pasteable("one\r\ntwo\rthree") == "one\ntwo\nthree")
    #expect(TerminalText.bracketed("framed\u{1B}") == nil)
    #expect(ZmxParsers.textChunks("\u{1B}\u{0}\u{7F}").isEmpty)
  }
}
