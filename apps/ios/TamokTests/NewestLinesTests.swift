import SwiftUI
@testable import Tamok
@testable import TamokClient
import Testing
import UIKit

/// TAM-282: the live card shows the newest lines of a long reply, with "…" in front of the first one.
struct NewestLinesTests {
  let font = Typography.uiFont(.callout, size: Typography.baseSize(.callout), weight: .regular)
  let width: CGFloat = 320
  let reply = DemoScript.streamingSentences.joined(separator: " ")

  func lines(_ string: String) -> Int {
    NewestLines.lineCount(string, width: width, font: font)
  }

  @Test func aShortReplyIsShownWhole() {
    let short = DemoScript.streamingSentences[0]
    #expect(NewestLines.start(of: short, suffix: " ▍", lines: 6, width: width, font: font) == nil)
  }

  @Test func aLongReplyShowsAsMuchOfItsEndAsFitsInSixLines() throws {
    let long = reply + " " + reply
    #expect(lines(long + " ▍") > 6)
    let start = try #require(NewestLines.start(of: long, suffix: " ▍", lines: 6, width: width, font: font))
    let shown = String(long[start...])
    #expect(long.hasSuffix(shown), "the newest text is shown to its end")
    #expect(lines(NewestLines.ellipsis + shown + " ▍") <= 6)
    #expect(long[long.index(before: start)] == " ", "the first shown line starts with a whole word")
    // One word earlier no longer fits, so no line is left empty.
    let (before, _) = NewestLines.neighbours(of: start, in: long, before: 1, after: 0)
    let earlier = try #require(before.last)
    #expect(lines(NewestLines.ellipsis + long[earlier...] + " ▍") > 6)
  }

  @Test func aWordLongerThanTheSnapIsCutInside() throws {
    let path = String(repeating: "src/config/parser/", count: 40)
    let start = try #require(NewestLines.start(of: path, lines: 2, width: width, font: font))
    #expect(start > path.startIndex)
    #expect(lines(NewestLines.ellipsis + path[start...]) <= 2)
  }

  @Test func aTextThatFillsEveryLineStillGetsAStart() {
    var words = DemoScript.streamingSentences[0].split(separator: " ").map(String.init)
    var text = ""
    while lines(text + " " + words[0] + " ▍") <= 6 {
      text += (text.isEmpty ? "" : " ") + words[0]
      words.append(words.removeFirst())
    }
    #expect(lines(text + " ▍") == 6)
    #expect(NewestLines.start(of: text, suffix: " ▍", lines: 6, width: width, font: font) == nil)
    #expect(NewestLines.start(of: text, suffix: " ▍", lines: 6, wholeBelow: 6, width: width, font: font) != nil)
  }

  @Test func theCacheSuggestsStartsAroundTheEstimate() {
    let cache = NewestLinesCache()
    let request = NewestLinesRequest(
      text: reply + " " + reply, suffix: " ▍", lines: 6, width: width, size: .large
    )
    let starts = cache.starts(for: request)
    #expect(starts.count > NewestLinesRequest.startsBefore + 1)
    #expect(starts == starts.sorted(), "longest first")
    #expect(cache.starts(for: request) == starts)
    #expect(cache.starts(for: NewestLinesRequest(text: "Short.", lines: 6, width: width, size: .large)).isEmpty)
  }

  @Test func theCacheTellsCanonicallyEquivalentTextsApart() {
    let cache = NewestLinesCache()
    let decomposed = String(repeating: "cafe\u{301} au lait, ", count: 40)
    let composed = decomposed.precomposedStringWithCanonicalMapping
    #expect(decomposed == composed && !decomposed.utf8.elementsEqual(composed.utf8))
    let request = { (text: String) in NewestLinesRequest(text: text, lines: 6, width: width, size: .large) }
    _ = cache.starts(for: request(decomposed))
    let starts = cache.starts(for: request(composed))
    #expect(!starts.isEmpty)
    #expect(starts == NewestLinesCache().starts(for: request(composed)), "the starts are indices into the new text")
  }
}
