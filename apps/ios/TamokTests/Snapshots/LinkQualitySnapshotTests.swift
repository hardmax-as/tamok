import SwiftUI
@testable import Tamok
import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct LinkQualitySnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func connectionPills(appearance: TamokSnapshot.Appearance) {
    let pills = VStack(spacing: 8) {
      ForEach([HostLinkQuality.unknown, .good, .moderate, .poor], id: \.self) { quality in
        ConnectionBanner(
          state: .live, hostName: "Studio", isDemo: false, latency: .milliseconds(32), quality: quality
        ) {}
      }
      ConnectionBanner(state: .connecting, hostName: "Studio", isDemo: false, quality: .poor) {}
    }
    .padding()
    .background(Palette.page)
    TamokSnapshot.assert(pills, named: appearance.rawValue, appearance: appearance, height: 320)
  }
}
