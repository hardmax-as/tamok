import SwiftTerm
@testable import Tamok
import TamokProtocol
import Testing
import UIKit

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalHistoryTests {
  @Test func readingKeepsTheSameRowsAndOffsetUntilExplicitReturn() throws {
    let view = TerminalScreenContainer()
    view.frame.size = CGSize(width: 390, height: 300)
    var screen = ScreenSnapshot(sessionId: "test", columns: 72, rows: 16, vt: "Live 91", capturedAt: Date())
    view.show(screen)
    view.layoutIfNeeded()
    let fit = view.zoomScale
    let page = TerminalHistory(text: (1 ... 91).map { "Line \($0)" }.joined(separator: "\n"), columns: 72)
    view.show(screen, history: page)
    #expect(view.alwaysBounceVertical && view.contentSize.height > view.bounds.height)
    #expect(view.zoomScale == fit)
    #expect(view.contentOffset.y > 0)
    view.contentOffset = .zero
    let rows = try #require(view.viewForZooming(in: view)?.subviews.compactMap { $0 as? TerminalHistoryRows }.first)
    func visible(_ text: String) -> Bool {
      rows.subviews.contains { ($0 as? UILabel)?.text == text }
    }
    #expect(visible("Line 1") && rows.subviews.count < 91)
    view.contentOffset.y = view.contentSize.height - view.bounds.height
    #expect(visible("Line 91"))
    let readingOffset = CGPoint(x: 0, y: 80)
    view.contentOffset = readingOffset
    screen.vt = "New output"
    screen.columns = 90
    view.show(screen, history: page)
    #expect(!rows.isHidden && view.terminal.isHidden)
    #expect(view.contentOffset == readingOffset)
    #expect(view.zoomScale == fit)
    view.show(screen)
    let grid = try #require(view.terminal.terminalContentSnapshot(region: .viewport))
    #expect(!view.terminal.isHidden && rows.superview == nil)
    #expect(grid.dimensions.cols == 90 && grid.rows.first?.text == "New output")
    #expect(view.contentOffset == .zero)
    #expect(view.zoomScale == view.minimumZoomScale)
    #expect(view.zoomScale < fit)
  }

  @Test func zoomedHistoryRestoresTheLivePanOnReturn() {
    let view = TerminalScreenContainer()
    view.frame.size = CGSize(width: 390, height: 300)
    var screen = ScreenSnapshot(sessionId: "test", columns: 72, rows: 40, vt: "Live", capturedAt: Date())
    view.show(screen)
    view.layoutIfNeeded()
    view.setZoomScale(1.5, animated: false)
    let liveOffset = CGPoint(x: 40, y: 100)
    #expect(view.contentSize.height - view.bounds.height >= liveOffset.y)
    view.contentOffset = liveOffset
    screen.vt = "Live redraw"
    view.show(screen)
    #expect(view.contentOffset == liveOffset && view.zoomScale == 1.5)

    let page = TerminalHistory(text: Array(repeating: "Row", count: 91).joined(separator: "\n"), columns: 72)
    view.show(screen, history: page)
    #expect(view.zoomScale == 1.5)
    #expect(view.contentOffset.x == liveOffset.x)
    let readingOffset = CGPoint(x: 60, y: 220)
    view.contentOffset = readingOffset
    screen.vt = "New output"
    view.show(screen, history: page)
    #expect(view.contentOffset == readingOffset)
    #expect(view.zoomScale == 1.5)

    view.show(screen)
    view.layoutIfNeeded()
    #expect(view.contentOffset == liveOffset)
    #expect(view.zoomScale == 1.5)
  }

  @Test func liveStatusDistinguishesDisconnectedHostFromUnsupportedSession() {
    let now = Date()
    #expect(TerminalHistoryPane.liveStatus(
      canRead: true, disconnectedWithHistory: false, connection: .live
    ) == "Pull down to read")
    #expect(TerminalHistoryPane.liveStatus(
      canRead: false, disconnectedWithHistory: false, connection: .live
    ) == "Terminal history unavailable")
    #expect(TerminalHistoryPane.liveStatus(
      canRead: false, disconnectedWithHistory: true, connection: .reconnecting(since: now, attempt: 1)
    ) == "Reconnecting…")
    #expect(TerminalHistoryPane.liveStatus(
      canRead: false, disconnectedWithHistory: true, connection: .connecting
    ) == "Reconnecting…")
    #expect(TerminalHistoryPane.liveStatus(
      canRead: false, disconnectedWithHistory: true, connection: .offline(since: now, reason: "timeout")
    ) == "Offline")
    #expect(TerminalHistoryPane.liveStatus(
      canRead: false, disconnectedWithHistory: true, connection: .unauthorized
    ) == "Pair again to read")
  }
}
