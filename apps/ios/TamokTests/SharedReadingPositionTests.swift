import SwiftTerm
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing
import UIKit

@Suite(.timeLimit(.minutes(5)))
struct SharedReadingPositionTests {
  @Test func aRetainedTerminalPassageAndChatMessageShareAnAnchorAcrossDifferentLayouts() throws {
    let reading = SessionReadingPosition()
    reading.chatLine = "Message number 12"
    reading.chatFraction = 0.75
    reading.switchPane(to: .terminal, following: false)
    let transfer = try #require(reading.terminal)
    let view = TerminalScreenContainer()
    view.shared = reading
    view.frame.size = CGSize(width: 390, height: 100)
    let lines = (0 ..< 100).map { "Message number " + String($0) }
    let page = TerminalHistory(text: lines.joined(separator: "\n"), columns: 72)
    let screen = ScreenSnapshot(sessionId: "first", columns: 72, rows: 16, vt: "Live", capturedAt: .now)
    view.show(screen, history: page)
    view.layoutIfNeeded()
    view.restore(transfer)
    let rowHeight = view.contentSize.height / CGFloat(lines.count)
    #expect(abs(view.contentOffset.y - 12 * rowHeight) < 1)

    view.contentOffset.y = 20.25 * rowHeight
    view.scrollViewDidEndDragging(view, willDecelerate: false)
    reading.switchPane(to: .chat, following: false)
    let chat = try #require(reading.chat)
    #expect(chat.anchor.index(in: ["Intro", "Message number 20", "End"]) == 1)
    view.restore(transfer)
    #expect(abs(view.contentOffset.y - 20.25 * rowHeight) < 1)
  }

  @Test func visitingChangesAndChatKeepsTheExactTerminalPositionUntilChatMoves() throws {
    let reading = SessionReadingPosition()
    reading.switchPane(to: .terminal, following: true)
    try reading.consumedTerminal(#require(reading.terminal).id)
    let retained = SessionReadingAnchor.passage("Only in terminal history", fraction: 0.2)
    reading.terminalAnchor = retained
    reading.switchPane(to: .changes, following: true)
    reading.switchPane(to: .chat, following: true)
    #expect(reading.chat?.anchor == retained)
    reading.chatLine = "Nearest transcript row"
    reading.switchPane(to: .terminal, following: false)
    #expect(reading.terminal == nil)
    reading.switchPane(to: .chat, following: false)
    reading.useChatPosition()
    reading.chatFraction = 0.5
    reading.switchPane(to: .changes, following: false)
    reading.switchPane(to: .terminal, following: false)
    #expect(reading.terminal?.anchor == .passage("Nearest transcript row", fraction: 0.5))
  }

  @Test func liveRoundTripsAndMissingEvidenceUseTheAvailableHistory() {
    let reading = SessionReadingPosition()
    reading.switchPane(to: .terminal, following: true)
    #expect(reading.terminal?.anchor == .live)
    reading.switchPane(to: .chat, following: true)
    #expect(reading.chat == nil)
    let missing = SessionReadingAnchor.passage("An older message", fraction: 0.5)
    #expect(missing.index(in: ["a", "b", "c"]) == 1 && missing.index(in: []) == nil)
    #expect(SessionReadingAnchor.passage("same line", fraction: 1)
      .index(in: ["same line", "another", "› same line"]) == 2)
    reading.reset()
    #expect(reading.chat == nil && reading.terminal == nil && reading.terminalAnchor == nil)
    var follow = FollowBottom()
    follow.restore(following: false)
    #expect(!follow.snapsOnHeightChange)
    follow.restore(following: true)
    #expect(follow.snapsOnHeightChange)
  }
}
