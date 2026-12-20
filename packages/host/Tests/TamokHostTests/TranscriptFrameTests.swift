import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Every transcript frame fits `WireLimits.maxFrameBytes`, measured as sent (TAM-179): an entry too large on its
/// own is trimmed by bytes instead of riding alone in an oversized frame that the app drops unread.
@Suite(.timeLimit(.minutes(5)))
struct TranscriptFrameTests {
  /// One user-perceived character built from many scalars: 16,384 of them pass the character cap but not a
  /// byte budget.
  static let heavyCharacter = "e" + String(repeating: "\u{0301}", count: 40)

  func size(_ frame: ServerFrame) throws -> Int {
    try #require(ClientConnection.encode(frame)).utf8.count
  }

  @Test func anEntryOverTheFrameLimitIsTrimmedToFit() throws {
    var heavy = TranscriptEntry(
      id: "heavy", role: .assistant, text: String(repeating: Self.heavyCharacter, count: WireLimits.maxTextCharacters)
    )
    heavy = SubscriptionStreams.capped(heavy)
    #expect(heavy.text.count == WireLimits.maxTextCharacters)
    #expect(TranscriptFrameBudget.encodedSize(heavy) > WireLimits.maxFrameBytes)
    let frames = SubscriptionStreams.transcriptFrames("s", [heavy], replace: true)
    #expect(frames.count == 1)
    #expect(try size(frames[0]) <= WireLimits.maxFrameBytes)
    guard case let .transcript(_, entries, replace) = frames[0] else {
      Issue.record("not a transcript")
      return
    }
    #expect(replace)
    #expect(entries.map(\.id) == ["heavy"])
    #expect(entries[0].text.hasSuffix("…"))
  }

  @Test func incrementalFramesAreBoundedToo() throws {
    // Appends go through the same path as the first replace: every one must fit.
    let output = String(repeating: "\u{1}", count: 2048) // a control character escapes to six bytes
    var tool = TranscriptEntry(id: "tool", role: .tool, text: "run", toolName: "Bash")
    tool.toolResult = ToolResult(failed: false, endedAt: nil, output: output)
    let long = String(repeating: "å", count: WireLimits.maxTextCharacters)
    let big = (0 ..< 12).map { TranscriptEntry(id: "big\($0)", role: .assistant, text: long) }
    let frames = SubscriptionStreams.transcriptFrames("s", big + [tool], replace: false, limit: 64 * 1024)
    #expect(frames.count > 1)
    var ids: [String] = []
    for frame in frames {
      #expect(try size(frame) <= 64 * 1024)
      guard case let .transcript(_, entries, replace) = frame else { continue }
      #expect(!replace)
      ids += entries.map(\.id)
    }
    #expect(ids == big.map(\.id) + ["tool"])
  }

  @Test func toolOutputIsTrimmedWhenItIsTheLargerPart() throws {
    var tool = TranscriptEntry(id: "tool", role: .tool, text: "short", toolName: "Bash")
    tool.toolResult = ToolResult(failed: false, endedAt: nil, output: String(repeating: "\u{1}", count: 2048))
    let fitted = try #require(TranscriptFrameBudget.fitted(tool, maxBytes: 2000))
    #expect(TranscriptFrameBudget.encodedSize(fitted) <= 2000)
    #expect(fitted.text == "short")
    #expect(fitted.toolResult?.output?.hasSuffix("…") == true)
  }

  @Test func aBatchKeepsTheNewestEntriesThatFit() {
    let text = String(repeating: "x", count: 1000)
    let entries = (0 ..< 100).map { TranscriptEntry(id: "e\($0)", role: .user, text: text) }
    let kept = SubscriptionStreams.newest(entries, within: 20 * 1024)
    #expect(!kept.isEmpty && kept.count < entries.count)
    #expect(kept.last?.id == "e99")
    #expect(kept == Array(entries.suffix(kept.count)))
  }

  @Test func trimmingCutsBetweenScalarsAndMarksTheCut() {
    let trimmed = TranscriptFrameBudget.trimmed("abcdéf", dropping: 2)
    #expect(trimmed == "ab…")
    #expect(TranscriptFrameBudget.trimmed("abc", dropping: 10) == "…")
  }
}
