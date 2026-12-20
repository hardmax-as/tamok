import SwiftUI

/// Static preview thumbnail for one concrete backdrop + Liquid Glass style, including a miniature bottom bar strip.
struct AppearanceThumbnail: View {
  let backdrop: WorkspaceBackdrop
  let style: WorkspaceGlassStyle

  var body: some View {
    let sidebarImage = WorkspaceGlassTextureCache.shared.image(for: backdrop, style: style, region: .sidebar)
    let mainImage = WorkspaceGlassTextureCache.shared.image(for: backdrop, style: style, region: .main)
    let base = WorkspaceChrome.solidWindowColor(for: backdrop)
    let ink: Color = backdrop == .light ? Color(white: 0.16) : Color(white: 0.90)
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        ZStack(alignment: .topLeading) {
          base
          Image(nsImage: sidebarImage).resizable().interpolation(.high)
          VStack(alignment: .leading, spacing: 3) {
            RoundedRectangle(cornerRadius: 2).fill(WorkspaceWordmark.auroraColor).frame(width: 16, height: 3)
            RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.45)).frame(width: 24, height: 3)
            RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.25)).frame(width: 20, height: 3)
          }
          .padding(6)
        }
        .frame(width: 40)
        Rectangle().fill(ink.opacity(0.14)).frame(width: 1)
        ZStack(alignment: .topLeading) {
          base
          Image(nsImage: mainImage).resizable().interpolation(.high)
          VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.20)).frame(width: 44, height: 4)
            RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.32)).frame(width: 60, height: 3)
            RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.18)).frame(width: 48, height: 3)
          }
          .padding(7)
        }
      }
      WorkspaceChrome.statusBarHairline(for: backdrop, reduceTransparency: false)
      WorkspaceChrome.statusBarSurface(
        backdrop: backdrop,
        style: style,
        barStyle: .hairlineFlat,
        reduceTransparency: false
      )
      .frame(height: 6)
    }
    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(ink.opacity(0.16), lineWidth: 1))
    .accessibilityHidden(true)
  }
}

/// Split preview thumbnail showing the dark backdrop on the left and Daggry Light on the right for System mode.
struct SystemBackdropThumbnail: View {
  let darkBackdrop: WorkspaceBackdrop
  let style: WorkspaceGlassStyle

  var body: some View {
    HStack(spacing: 0) {
      AppearanceThumbnail(backdrop: darkBackdrop, style: style)
        .clipShape(Rectangle())
      Rectangle()
        .fill(Color.primary.opacity(0.20))
        .frame(width: 1)
      AppearanceThumbnail(backdrop: .light, style: style)
        .clipShape(Rectangle())
    }
    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .stroke(Color.primary.opacity(0.16), lineWidth: 1)
    )
    .accessibilityHidden(true)
  }
}

struct AppearanceDefaultBadge: View {
  var body: some View {
    Text("Default")
      .font(.system(size: 9, weight: .semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 4)
      .padding(.vertical, 1)
      .background(.quaternary, in: Capsule())
  }
}

func appearanceCardBackground(selected: Bool) -> some View {
  RoundedRectangle(cornerRadius: 10, style: .continuous)
    .fill(selected ? WorkspaceChrome.selection.opacity(0.10) : Color.primary.opacity(0.03))
}

func appearanceCardBorder(selected: Bool) -> some View {
  RoundedRectangle(cornerRadius: 10, style: .continuous)
    .stroke(
      selected ? WorkspaceChrome.selection.opacity(0.65) : Color.primary.opacity(0.10),
      lineWidth: selected ? 1.5 : 1
    )
}
