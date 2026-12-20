import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.serialized, .timeLimit(.minutes(5)))
struct ControlGlassSnapshotTests {
  enum Display: String, CaseIterable, Sendable {
    case standard, largeText, reducedTransparency, increasedContrast
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, Display.allCases)
  func session(appearance: TamokSnapshot.Appearance, display: Display) {
    let model = ComposerSnapshotTests.model(.empty)
    model.store.apply(.transcript(sessionId: model.sessionId, entries: [
      TranscriptEntry(id: "user", role: .user, text: "Run the parser tests."),
      TranscriptEntry(id: "answer", role: .assistant, text: "All parser tests passed."),
    ], replace: true))
    let screen = NavigationStack {
      SessionDetailView(sessionId: model.sessionId, store: model.store, client: model.client)
    }
    .environment(model.store)
    .environment(\._accessibilityReduceMotion, true)
    .environment(\._accessibilityReduceTransparency, display == .reducedTransparency)
    .environment(\._colorSchemeContrast, display == .increasedContrast ? .increased : .standard)
    UIView.performWithoutAnimation {
      TamokSnapshot.assert(
        screen, named: "\(appearance.rawValue)-\(display.rawValue)", appearance: appearance,
        size: display == .largeText ? .accessibility3 : .large, drawHierarchyInKeyWindow: true, height: 810
      )
    }
  }

  @Test(arguments: [320, 375, 440], [DynamicTypeSize.large, .accessibility3])
  func inbox(width: Int, size: DynamicTypeSize) {
    let pill = ConnectionPill.make(state: .live, pairedName: "Build Mac", hostStatus: nil, latency: nil, isDemo: false)
    TamokSnapshot.assert(
      InboxControlGlassHost(pill: pill), named: "\(width)-\(TamokSnapshot.name(size))", appearance: .dark, size: size,
      drawHierarchyInKeyWindow: true, width: CGFloat(width), height: 215
    )
  }
}

private struct InboxControlGlassHost: View {
  let pill: ConnectionPill
  @FocusState private var searchFocused: Bool

  var body: some View {
    VStack(spacing: 4) {
      InboxHeaderBar(
        status: InboxHeaderStatus(connections: [pill]), progress: 1, mode: .constant(.machine),
        showsGroupMenu: false, scrollToTop: {}, openConnections: {}
      )
      InboxSearchField(query: .constant(""), focused: $searchFocused)
      InboxControls(mode: .constant(.machine), sort: .constant(.defaultOrder), collapseAll: {}, expandAll: {})
    }
    .environment(\._accessibilityReduceMotion, true)
    .padding(.horizontal, 16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.page)
  }
}
