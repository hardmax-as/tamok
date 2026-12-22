import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct ChatTimeSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases, TamokSnapshot.typeSizes)
  func chatTimes(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let midnight = calendar.startOfDay(for: .now)
    let entries = [
      TranscriptEntry(
        id: "old", role: .assistant, text: "The first run passed.",
        timestamp: Date(timeIntervalSince1970: 1_704_110_400)
      ),
      TranscriptEntry(id: "u", role: .user, text: "How did the tests go?", timestamp: midnight.addingTimeInterval(-60)),
      TranscriptEntry(
        id: "a", role: .assistant, text: "All tests passed.",
        timestamp: midnight.addingTimeInterval(37), turnDurationMs: 97000
      ),
    ]
    let chat = ChatView(entries: entries, hasTranscript: true, live: nil, reply: nil, follow: .constant(FollowBottom()))
      .background(Palette.page)
      .environment(\.timeZone, .gmt)
      .environment(\.calendar, calendar)
      .environment(\.locale, Locale(identifier: "en_GB"))
    TamokSnapshot.assert(
      chat, named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))", appearance: appearance, size: size,
      scrollsToBottom: true, height: size.isAccessibilitySize ? 760 : 450
    )
  }
}
