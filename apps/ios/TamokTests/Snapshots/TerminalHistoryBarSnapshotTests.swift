import Foundation
import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

/// The terminal pane's bar under the grid (TAM-175): its status and the Earlier output button in white, the caption
/// in grey, on the terminal's black and never cyan, in light and dark mode.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct TerminalHistoryBarSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func bar(appearance: TamokSnapshot.Appearance) {
    TamokSnapshot.assert(Self.pane, named: "bar-\(appearance.rawValue)", appearance: appearance, height: 140)
  }

  static var pane: some View {
    TerminalHistoryPane(
      snapshot: ScreenSnapshot(
        sessionId: "s1", columns: 40, rows: 4, vt: "$ swift test\nAll 278 tests passed.\n$ ",
        capturedAt: Date(timeIntervalSince1970: 1_796_500_000)
      ),
      instance: nil,
      connectionID: UUID(),
      capabilities: [.readScreen, .readTerminalHistory],
      client: FakeHostClient(),
      caption: { _ in "40×4 · 21:17 · read-only · pinch to zoom" },
      openChat: {},
      userScrolled: { _, _ in }
    )
  }
}
