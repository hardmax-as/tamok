import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct SessionRowStatusSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func statusRows(appearance: TamokSnapshot.Appearance) {
    TamokSnapshot.assert(rows, named: appearance.rawValue, appearance: appearance, height: 370)
  }

  @Test func reduceMotion() {
    TamokSnapshot.assert(
      rows.environment(\._accessibilityReduceMotion, true),
      named: "steady", appearance: .dark, height: 370
    )
  }

  @Test func completionAndMotionHaveIndependentCues() {
    #expect(StatusStyle.symbol(for: .done) == "checkmark.circle")
    #expect(StatusEdge.color(for: .done) == nil)
    #expect(StatusEdge.color(for: .idle) == nil)
    #expect(StatusEdge.color(for: .working) != nil)
    #expect(!SessionStatusMark.breathes(.done, reduceMotion: false))
    #expect(!SessionStatusMark.breathes(.working, reduceMotion: true))
    #expect(SessionStatusMark.breathes(.working, reduceMotion: false))
  }

  private var rows: some View {
    VStack(spacing: 8) {
      ForEach([SessionState.done, .working, .idle], id: \.self) { state in
        let session = SessionSummary(
          id: StatusStyle.label(for: state), title: "Review changes", agent: "codex", source: "terminal",
          cwd: "/dev/trail", state: state, statusSource: .hook, updatedAt: .distantPast
        )
        SessionRow(session: session, activityTime: "2m", isPinned: false, hostName: nil, connection: nil)
      }
    }
    .padding(8)
    .background(Palette.page)
  }
}
