import SwiftUI

extension WorkspaceChrome {
  /// Bottom status bar surface: translucent Liquid Glass matched to the sidebar's bottom edge on the
  /// leading side and flowing smoothly into the main terminal backdrop in `.hairlineFlat` (B1 default),
  /// or full sidebar texture glass in `.glassPills`.
  @ViewBuilder
  static func statusBarSurface(
    backdrop: WorkspaceBackdrop,
    style: WorkspaceGlassStyle,
    barStyle: WorkspaceStatusBarStyle = .hairlineFlat,
    reduceTransparency: Bool
  ) -> some View {
    if barStyle == .hairlineFlat {
      if reduceTransparency {
        LinearGradient(
          colors: [solidSidebarColor(for: backdrop), flatStatusBarColor(for: backdrop)],
          startPoint: .leading,
          endPoint: .trailing
        )
      } else {
        ZStack {
          Color.clear.glassEffect(.regular, in: Rectangle())
          flatStatusBarGlassTint(for: backdrop)
        }
      }
    } else if reduceTransparency {
      solidSidebarColor(for: backdrop)
    } else {
      let texture = WorkspaceGlassTextureCache.shared.image(for: backdrop, style: style, region: .sidebar)
      ZStack {
        Color.clear.glassEffect(.regular, in: Rectangle())
        Image(nsImage: texture).resizable().interpolation(.high).allowsHitTesting(false)
      }
    }
  }

  /// Seamlessly matches the bottom pixel of `WorkspaceGlassTextureCache`'s `.sidebar` region on the
  /// leading edge and transitions gently toward the `.main` region on the trailing edge.
  @ViewBuilder
  private static func flatStatusBarGlassTint(for backdrop: WorkspaceBackdrop) -> some View {
    switch backdrop {
    case .tamokdalen:
      ZStack {
        LinearGradient(
          colors: [
            Color(red: 0.03, green: 0.06, blue: 0.10).opacity(0.64),
            Color(red: 0.03, green: 0.07, blue: 0.125).opacity(0.60),
            Color(red: 0.04, green: 0.085, blue: 0.14).opacity(0.58),
          ],
          startPoint: .leading,
          endPoint: .trailing
        )
        LinearGradient(
          colors: [Color(red: 0.16, green: 0.72, blue: 0.56).opacity(0.04), .clear],
          startPoint: .trailing,
          endPoint: .center
        )
      }
    case .dark:
      LinearGradient(
        colors: [
          Color(red: 0.04, green: 0.05, blue: 0.06).opacity(0.48),
          Color(red: 0.04, green: 0.05, blue: 0.06).opacity(0.42),
        ],
        startPoint: .leading,
        endPoint: .trailing
      )
    case .light:
      LinearGradient(
        colors: [
          Color(red: 0.91, green: 0.93, blue: 0.96).opacity(0.53),
          Color(red: 0.91, green: 0.93, blue: 0.96).opacity(0.48),
        ],
        startPoint: .leading,
        endPoint: .trailing
      )
    }
  }

  /// Top 1 pt hairline border for the bottom status bar; Tamokdalen fades gently on the leading edge
  /// so the sidebar-to-bar junction stays calm while keeping a subtle aurora accent across the bar.
  @ViewBuilder
  static func statusBarHairline(for backdrop: WorkspaceBackdrop, reduceTransparency: Bool) -> some View {
    switch backdrop {
    case .tamokdalen:
      LinearGradient(
        colors: [
          Color(red: 0.24, green: 0.56, blue: 0.68).opacity(reduceTransparency ? 0.28 : 0.12),
          Color(red: 0.18, green: 0.78, blue: 0.62).opacity(reduceTransparency ? 0.46 : 0.24),
          Color(red: 0.24, green: 0.56, blue: 0.68).opacity(reduceTransparency ? 0.34 : 0.18),
        ],
        startPoint: .leading,
        endPoint: .trailing
      )
      .frame(height: 1)
    case .dark:
      Rectangle()
        .fill(Color.primary.opacity(reduceTransparency ? 0.22 : 0.08))
        .frame(height: 1)
    case .light:
      Rectangle()
        .fill(Color.primary.opacity(reduceTransparency ? 0.22 : 0.10))
        .frame(height: 1)
    }
  }

  static func flatStatusBarColor(for backdrop: WorkspaceBackdrop) -> Color {
    switch backdrop {
    case .tamokdalen: Color(red: 0.05, green: 0.09, blue: 0.14)
    case .dark: Color(red: 0x14 / 255, green: 0x16 / 255, blue: 0x18 / 255)
    case .light: Color(red: 0xE8 / 255, green: 0xEE / 255, blue: 0xF4 / 255)
    }
  }
}
