import SwiftUI
@testable import Tamok
import TamokClient
import Testing

@Suite(.serialized, .timeLimit(.minutes(5)))
struct InboxSearchHeaderSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases, [false, true])
  func scrolledSearchHeader(appearance: TamokSnapshot.Appearance, broadcast: Bool) {
    for size in [DynamicTypeSize.large, .accessibility5] {
      checkHeader(appearance: appearance, size: size, broadcast: broadcast)
    }
  }

  private func checkHeader(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize, broadcast: Bool) {
    let status = InboxHeaderStatus(connections: [
      ConnectionPill.make(
        state: .live, pairedName: "MacBook Pro (5)", hostStatus: nil,
        latency: .milliseconds(32), isDemo: false, quality: .good
      ),
    ])
    let width: CGFloat = broadcast ? 390 : 402
    let header = HStack(spacing: 4) {
      if broadcast {
        capsule("paperplane", label: "Broadcast")
      }
      InboxHeaderBar(
        status: status, progress: 1, mode: .constant(.folder), showsGroupMenu: true,
        scrollToTop: {}, openConnections: {}, revealSearch: {}
      )
      .frame(maxWidth: width - (broadcast ? 128 : 72))
      Spacer(minLength: 0)
      capsule("gearshape", label: "Settings")
    }
    .padding(.horizontal, 16)
    .background(Palette.page)
    .environment(\._accessibilityReduceMotion, true)
    .environment(\._accessibilityReduceTransparency, true)
    TamokSnapshot.assert(
      header, named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))-\(broadcast ? "broadcast" : "single")",
      appearance: appearance, size: size, width: width, height: 64
    )
  }

  private func capsule(_ symbol: String, label: String) -> some View {
    Button {} label: {
      Image(systemName: symbol)
        .font(.system(size: 20))
        .frame(width: 44, height: 44)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .controlGlass(interactive: true)
  }
}
