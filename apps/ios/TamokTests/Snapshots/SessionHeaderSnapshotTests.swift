import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The session header's small parts (TAM-170, TAM-150): the Chat / Terminal / Changes glass switch with each pane
/// selected, and the state ring on the agent mark for every state, in light and dark; then the same under Reduce
/// Transparency (solid switch) with Differentiate Without Color (state symbols on the marks). The renderer draws no
/// Liquid Glass, and the working ring is shown steady (Reduce Motion) so the image does not depend on its phase.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct SessionHeaderSnapshotTests {
  static let states: [(SessionState, Bool)] = [
    (.working, false), (.needsYou(reason: .permission), false), (.failed, false), (.idle, false), (.done, false),
    (.working, true), (.done, true),
  ]

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func switchAndStatusMarks(appearance: TamokSnapshot.Appearance) {
    TamokSnapshot.assert(Self.scene, named: "header-\(appearance.rawValue)", appearance: appearance, height: 260)
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func reduceTransparencyAndDifferentiateWithoutColor(appearance: TamokSnapshot.Appearance) {
    TamokSnapshot.assert(
      Self.scene
        .environment(\._accessibilityReduceTransparency, true)
        .environment(\._accessibilityDifferentiateWithoutColor, true),
      named: "accessibility-\(appearance.rawValue)",
      appearance: appearance,
      height: 260
    )
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, TamokSnapshot.typeSizes)
  func expandedAndCompact(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    let switches = VStack(spacing: 8) {
      SessionModeSwitch(mode: .constant(.chat))
      ForEach(SessionDetailModel.Mode.allCases) { pane in
        SessionModeSwitch(mode: .constant(pane), compact: true)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.page)
    TamokSnapshot.assert(
      switches, named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance, size: size, height: 240
    )
  }

  @Test(arguments: SessionDetailModel.Mode.allCases, TamokSnapshot.typeSizes + [.accessibility5])
  func compactFitsInsideTheExpandedSwitcher(pane: SessionDetailModel.Mode, size: DynamicTypeSize) {
    func measure(compact: Bool) -> CGSize {
      let switcher = SessionModeSwitch(mode: .constant(pane), compact: compact)
        .environment(\.dynamicTypeSize, size)
        .fixedSize()
      return UIHostingController(rootView: switcher).sizeThatFits(in: CGSize(width: 320, height: 100))
    }
    let compact = measure(compact: true)
    let expanded = measure(compact: false)
    #expect(compact.width < expanded.width)
    #expect(compact.height >= 44)
    #expect(expanded.width <= 320)
  }

  static var scene: some View {
    VStack(spacing: 16) {
      ForEach(SessionDetailModel.Mode.allCases) { mode in
        SessionModeSwitch(mode: .constant(mode))
      }
      HStack(spacing: 14) {
        ForEach(Array(states.enumerated()), id: \.offset) { _, item in
          SessionStatusMark(state: item.0, uncertain: item.1, mark: .claude, installed: nil)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.page)
    .environment(\._accessibilityReduceMotion, true)
  }
}
