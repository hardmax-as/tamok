import SwiftUI

extension View {
  /// The sidebar's list runs under the title bar and `header`; rows that scroll up under the traffic lights, the
  /// title bar buttons and the header fade and blur with the system's soft scroll edge effect (macOS 26).
  func sidebarScrollEdge(@ViewBuilder header: () -> some View) -> some View {
    scrollEdgeEffectStyle(.soft, for: .top)
      .safeAreaBar(edge: .top, content: header)
  }
}
