import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Antigravity wraps each typed message in `<USER_REQUEST>` and appends its own context blocks. The chat shows only
/// the typed text, so the phone can match the transcript row to the message it sent.
@Suite(.timeLimit(.minutes(1)))
struct GeminiUserRequestTests {
  @Test func scrubbedTranscriptUnwrapsRequestsAndDropsContextBlocks() throws {
    let data = try Fixture.data("real/gemini/user-request-wrapped.jsonl")
    let entries = GeminiParsers.transcript(data, limit: 20)
    let users = entries.filter { $0.role == .user }.map(\.text)
    #expect(users == [
      "Can you check why the parser tests time out?",
      "Fix it, then run:\n\n  swift test --filter ParserTests",
      "Why does the log show `<USER_REQUEST>` and `</USER_REQUEST>` around my text?\nKeep <b>this</b> as typed.",
      "A request whose closing tag was cut off",
      "Plain text without any wrapper.",
    ])
    for text in users {
      #expect(!text.contains("ADDITIONAL_METADATA"))
      #expect(!text.contains("USER_SETTINGS_CHANGE"))
      #expect(!text.hasPrefix("<USER_REQUEST>"))
    }
    #expect(entries.first { $0.role == .assistant }?.text == "The parser waits on a lock that is never released.")
  }

  @Test func ordinaryTextAndUserWrittenXMLAreUntouched() {
    #expect(GeminiParsers.unwrapUserRequest("Just a message") == "Just a message")
    #expect(GeminiParsers.unwrapUserRequest("  padded\n") == "padded")
    // Lower-case or unknown trailing tags typed by the user stay when there is no wrapper.
    #expect(GeminiParsers.unwrapUserRequest("Render <note>hi</note>") == "Render <note>hi</note>")
    #expect(GeminiParsers.unwrapUserRequest("Use\n<CONFIG>a</CONFIG>") == "Use\n<CONFIG>a</CONFIG>")
    // Inside the wrapper, a user's own trailing XML block is kept; only blocks after the wrapper go.
    let wrapped =
      "<USER_REQUEST>\nUse\n<CONFIG>a</CONFIG>\n</USER_REQUEST>\n"
        + "<ADDITIONAL_METADATA>\nt\n</ADDITIONAL_METADATA>"
    #expect(GeminiParsers.unwrapUserRequest(wrapped) == "Use\n<CONFIG>a</CONFIG>")
  }

  @Test func metadataWithoutWrapperAndEmptyRequestsAreHandled() {
    let metadataOnly = "Hello\n<ADDITIONAL_METADATA>\nThe current local time is: now.\n</ADDITIONAL_METADATA>"
    #expect(GeminiParsers.unwrapUserRequest(metadataOnly) == "Hello")
    #expect(GeminiParsers
      .cleanUserText("<USER_REQUEST>\n\n</USER_REQUEST>\n<ADDITIONAL_METADATA>x</ADDITIONAL_METADATA>") == nil)
    #expect(GeminiParsers.cleanUserText(nil) == nil)
    // A block glued to the end of a line is not a separate context block.
    #expect(GeminiParsers.unwrapUserRequest("a<ADDITIONAL_METADATA>x</ADDITIONAL_METADATA>")
      == "a<ADDITIONAL_METADATA>x</ADDITIONAL_METADATA>")
  }

  @Test func unexpectedTextAfterTheWrapperIsKept() {
    let text = "<USER_REQUEST>\nhi\n</USER_REQUEST>\nstray words\n<ADDITIONAL_METADATA>\nt\n</ADDITIONAL_METADATA>"
    #expect(GeminiParsers.unwrapUserRequest(text) == "hi\nstray words")
  }
}
