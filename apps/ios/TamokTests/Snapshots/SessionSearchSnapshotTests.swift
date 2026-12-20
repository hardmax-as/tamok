import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct SessionSearchSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func selectedConversation(appearance: TamokSnapshot.Appearance) {
    let now = Date(timeIntervalSince1970: 10000)
    let hit = AgentSearchHit(
      title: "Checkout timeout",
      snippet: "Retry the checkout request after refreshing the token.",
      agent: .codex,
      folder: "/dev/shop",
      worktree: "/dev/shop",
      project: "/dev/shop",
      messageCount: 42,
      lastActivity: now.addingTimeInterval(-720),
      sessionId: UUID()
    )
    TamokSnapshot.assert(
      SessionSearchResultRow(hit: hit, query: "checkout", selected: true, now: now)
        .padding().background(Palette.page).environment(\.locale, Locale(identifier: "en_US")),
      named: appearance.rawValue, appearance: appearance, height: 150
    )
  }
}
