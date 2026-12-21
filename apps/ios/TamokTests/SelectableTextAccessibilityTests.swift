import SwiftUI
@testable import Tamok
import Testing
import UIKit

/// VoiceOver reads what a chat message says once, and then when it was sent. The text is the label. A `UITextView` can
/// speak its text as its value too, so the value is the time or empty, never the text.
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

  /// Text that no row gives a time: the value must not repeat the label. `ReadOnlySelectableTextView` answers for
  /// itself, so this holds whether or not UIKit's accessibility code is loaded in the test process.
  @Test func textWithoutATimeIsSpokenOnce() throws {
    let markdown = try AttributedString(markdown: "A **bold** heading")
    let views: [(String, AnyView)] = [
      ("plain", AnyView(SelectableTextView(plain: "Run the parser tests again"))),
      ("markdown", AnyView(SelectableTextView(markdown: markdown, isHeader: true))),
      ("code", AnyView(SelectableTextView(code: AttributedString("let x = 1")))),
      ("reply", AnyView(AssistantMarkdownView(text: "Understood. Working on it."))),
    ]
    for (name, content) in views {
      let view = try #require(Mounted(content, size: .large).textView, "\(name)")
      #expect(view.accessibilityLabel?.isEmpty == false, "\(name)")
      #expect(view.accessibilityValue == "", "\(name)")
    }
  }

  @Test func everyBlockOfAReplyIsSpokenOnce() {
    let reply = "# Plan\n\nKeep the lexer.\n\n- First step\n- Second step\n\n```swift\nlet x = 1\n```"
    for content in [
      AnyView(AssistantMarkdownView(text: reply)),
      AnyView(AssistantMarkdownView(text: reply).accessibilityValue(Text(verbatim: "Finished 9:42"))),
    ] {
      let texts = Mounted(content, size: .large).textViews
      let labels = Set(texts.map(\.accessibilityLabel))
      #expect(labels == ["Plan", "Keep the lexer.", "First step", "Second step", "let x = 1"])
      for text in texts {
        #expect(text.accessibilityValue != text.accessibilityLabel)
      }
    }
  }

  @Test func aTimeOfItsOwnFollowsUpdatesAndCanGoAway() throws {
    let mounted = Mounted(SelectableTextView(plain: "All 48", accessibilityValue: "Sent 9:41"), size: .large)
    let view = try #require(mounted.textView)
    mounted.update(SelectableTextView(plain: "All 48 tests", accessibilityValue: "Sent 9:41"), size: .large)
    #expect(view.accessibilityValue == "Sent 9:41")
    mounted.update(SelectableTextView(plain: "All 48 tests"), size: .large)
    #expect(view.accessibilityValue == "")
  }

  /// A row sets its time from outside. An update of the text must not clear it.
  @Test func anUpdateKeepsAValueSetFromOutside() throws {
    let mounted = Mounted(SelectableTextView(plain: "All 48"), size: .large)
    let view = try #require(mounted.textView)
    view.accessibilityValue = "Finished 9:42"
    mounted.update(SelectableTextView(plain: "All 48 tests pass."), size: .large)
    #expect(view.accessibilityLabel == "All 48 tests pass.")
    #expect(view.accessibilityValue == "Finished 9:42")
  }
}
