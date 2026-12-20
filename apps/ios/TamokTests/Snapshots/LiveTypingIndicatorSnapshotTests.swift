import SwiftUI
@testable import Tamok
import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LiveTypingIndicatorSnapshotTests {
  @Test(arguments: [DynamicTypeSize.large, .accessibility5])
  func longInstructions(size: DynamicTypeSize) {
    let states: [(String, SessionDetailModel.LiveTypingStatus)] = [
      ("terminal-changed", .stopped(LiveDraftTracker.terminalChanged)),
      ("unconfirmed", .stopped(LiveDraftTracker.unconfirmed)),
      ("waiting", .waiting("The agent is waiting for an answer. Live typing resumes after it.")),
    ]
    for (name, status) in states {
      TamokSnapshot.assert(
        LiveTypingIndicator(status: status)
          .padding(.horizontal, 12)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Palette.page),
        named: "\(name)-\(TamokSnapshot.name(size))", appearance: .light,
        size: size, width: 375, height: size.isAccessibilitySize ? 640 : 96
      )
    }
  }
}
