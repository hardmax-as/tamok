import SwiftUI
@testable import Tamok
import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct InboxNavigationSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases, [DynamicTypeSize.large, .accessibility3])
  func groupingControls(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    let name = "\(appearance.rawValue)-\(TamokSnapshot.name(size))"
    let host = "Build Mac"
    let pill = ConnectionPill.make(state: .live, pairedName: host, hostStatus: nil, latency: nil, isDemo: false)
    let compact = InboxHeaderBar(
      status: InboxHeaderStatus(connections: [pill]), progress: 1, mode: .constant(.folder),
      showsGroupMenu: true, scrollToTop: {}, openConnections: {}
    )
    .frame(maxWidth: 390 - 128)
    .environment(\._accessibilityReduceMotion, true)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.page)
    TamokSnapshot.assert(compact, named: "scrolled-\(name)", appearance: appearance, size: size, height: 64)

    let expanded = VStack(alignment: .leading) {
      InboxExpandedHeader(progress: 0) {
        ConnectionBanner(state: .live, hostName: host, isDemo: false, retry: {})
      }
      InboxControls(mode: .constant(.folder), sort: .constant(.defaultOrder), collapseAll: {}, expandAll: {})
    }
    .environment(\._accessibilityReduceMotion, true)
    .tint(Palette.ink)
    .padding(.horizontal, 16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.page)
    TamokSnapshot.assert(
      expanded, named: "at-top-\(name)", appearance: appearance, size: size,
      height: size.isAccessibilitySize ? 340 : 235
    )
  }
}
