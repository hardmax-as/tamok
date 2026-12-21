import SwiftUI
@testable import Tamok
import Testing
import UIKit

/// VoiceOver reads what a chat message says, and then when it was sent. A `UITextView` speaks its text as its
/// accessibility value, which the message rows replace with the time, so the text must be the label.
@MainActor
@Suite(.timeLimit(.minutes(5)), .serialized)
struct SelectableTextAccessibilityTests {
  typealias Mounted = SelectableTextDynamicTypeTests.Mounted

  @Test func aUserMessageSpeaksItsTextAndThenItsTime() throws {
    let message = SelectableTextView(
      plain: "Run the parser tests again", accessibilityIdentifier: "transcript-user-1", accessibilityValue: "Sent 9:41"
    )
    let view = try #require(Mounted(message, size: .large).textView)
    #expect(view.accessibilityLabel == "Run the parser tests again")
    #expect(view.accessibilityValue == "Sent 9:41")
    #expect(view.accessibilityIdentifier == "transcript-user-1")
  }

  @Test func anAssistantReplyKeepsItsTextUnderTheRowsTime() throws {
    let reply = AssistantMarkdownView(text: "Understood. Working on it.")
      .accessibilityValue(Text(verbatim: "Finished 9:42"))
    let view = try #require(Mounted(reply, size: .large).textView)
    #expect(view.accessibilityLabel == "Understood. Working on it.")
  }

  @Test func markdownAndCodeSpeakTheirPlainText() throws {
    let markdown = try AttributedString(markdown: "Keep **the** trailing `comma` here")
    let paragraph = try #require(Mounted(SelectableTextView(markdown: markdown), size: .large).textView)
    #expect(paragraph.accessibilityLabel == "Keep the trailing comma here")
    let code = try #require(Mounted(SelectableTextView(code: AttributedString("let x = 1")), size: .large).textView)
    #expect(code.accessibilityLabel == "let x = 1")
  }

  @Test func aStreamedReplyUpdatesTheLabel() throws {
    let mounted = Mounted(SelectableTextView(plain: "All 48"), size: .large)
    mounted.update(SelectableTextView(plain: "All 48 tests pass."), size: .large)
    let view = try #require(mounted.textView)
    #expect(view.accessibilityLabel == "All 48 tests pass.")
  }
}
