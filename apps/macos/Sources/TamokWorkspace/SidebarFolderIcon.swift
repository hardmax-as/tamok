import SwiftUI

/// Visual style for plain (non-Git) folder icons in the sidebar.
/// Defaults to `.aurora` (muted aurora-teal two-tone silhouette), with `.slate` and `.monochrome` options in Settings.
nonisolated enum SidebarFolderIconStyle: String, CaseIterable, Identifiable, Sendable {
  case aurora
  case slate
  case monochrome

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .aurora: "Aurora"
    case .slate: "Slate"
    case .monochrome: "Monochrome"
    }
  }

  var isDefault: Bool {
    self == .aurora
  }
}

/// Crisp vector folder icon styled to match Tamok's Polar Night and Dawn palette instead of bright system blue.
struct SidebarFolderMark: View {
  let style: SidebarFolderIconStyle
  var tintColor: Color?
  var size: CGFloat = 15
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Canvas { context, canvasSize in
      let scaleX = canvasSize.width / 20
      let scaleY = canvasSize.height / 20
      var scaled = context
      scaled.scaleBy(x: scaleX, y: scaleY)

      switch style {
      case .monochrome:
        let stroke = tintColor ?? (colorScheme == .light
          ? Color(red: 0x5B / 255, green: 0x6D / 255, blue: 0x7E / 255)
          : Color(red: 0x85 / 255, green: 0x9B / 255, blue: 0xB0 / 255))
        scaled.stroke(
          Self.outlinePath(),
          with: .color(stroke),
          style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
        )
      case .aurora, .slate:
        let (back, front) = fillColors
        scaled.fill(Self.backPath(), with: .color(back))
        scaled.fill(Self.frontPath(), with: .color(front))
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }

  private var fillColors: (back: Color, front: Color) {
    if let tintColor {
      return (tintColor.opacity(0.62), tintColor.opacity(0.92))
    }
    switch (style, colorScheme == .light) {
    case (.aurora, false):
      return (
        Color(red: 0x2B / 255, green: 0x5C / 255, blue: 0x58 / 255),
        Color(red: 0x46 / 255, green: 0x8F / 255, blue: 0x83 / 255)
      )
    case (.aurora, true):
      return (
        Color(red: 0x28 / 255, green: 0x65 / 255, blue: 0x5D / 255),
        Color(red: 0x3D / 255, green: 0x86 / 255, blue: 0x7A / 255)
      )
    case (.slate, false):
      return (
        Color(red: 0x5D / 255, green: 0x77 / 255, blue: 0x8F / 255),
        Color(red: 0x77 / 255, green: 0x93 / 255, blue: 0xAC / 255)
      )
    case (.slate, true):
      return (
        Color(red: 0x4E / 255, green: 0x68 / 255, blue: 0x80 / 255),
        Color(red: 0x68 / 255, green: 0x83 / 255, blue: 0x9C / 255)
      )
    case (.monochrome, _):
      return (.secondary, .secondary)
    }
  }

  private static func backPath() -> Path {
    Path { path in
      path.move(to: CGPoint(x: 2.5, y: 5.6))
      path.addQuadCurve(to: CGPoint(x: 4.6, y: 3.5), control: CGPoint(x: 2.5, y: 3.5))
      path.addLine(to: CGPoint(x: 7.9, y: 3.5))
      path.addQuadCurve(to: CGPoint(x: 9.2, y: 4.1), control: CGPoint(x: 8.6, y: 3.5))
      path.addLine(to: CGPoint(x: 10.3, y: 5.3))
      path.addLine(to: CGPoint(x: 15.4, y: 5.3))
      path.addQuadCurve(to: CGPoint(x: 17.5, y: 7.4), control: CGPoint(x: 17.5, y: 5.3))
      path.addLine(to: CGPoint(x: 17.5, y: 14.4))
      path.addQuadCurve(to: CGPoint(x: 15.4, y: 16.5), control: CGPoint(x: 17.5, y: 16.5))
      path.addLine(to: CGPoint(x: 4.6, y: 16.5))
      path.addQuadCurve(to: CGPoint(x: 2.5, y: 14.4), control: CGPoint(x: 2.5, y: 16.5))
      path.closeSubpath()
    }
  }

  private static func frontPath() -> Path {
    Path(roundedRect: CGRect(x: 2.5, y: 6.6, width: 15, height: 9.9), cornerSize: CGSize(width: 2.0, height: 2.0))
  }

  private static func outlinePath() -> Path {
    Path { path in
      path.move(to: CGPoint(x: 2.8, y: 5.8))
      path.addQuadCurve(to: CGPoint(x: 4.6, y: 4.0), control: CGPoint(x: 2.8, y: 4.0))
      path.addLine(to: CGPoint(x: 7.8, y: 4.0))
      path.addLine(to: CGPoint(x: 9.3, y: 5.5))
      path.addLine(to: CGPoint(x: 15.4, y: 5.5))
      path.addQuadCurve(to: CGPoint(x: 17.2, y: 7.3), control: CGPoint(x: 17.2, y: 5.5))
      path.addLine(to: CGPoint(x: 17.2, y: 14.2))
      path.addQuadCurve(to: CGPoint(x: 15.4, y: 16.0), control: CGPoint(x: 17.2, y: 16.0))
      path.addLine(to: CGPoint(x: 4.6, y: 16.0))
      path.addQuadCurve(to: CGPoint(x: 2.8, y: 14.2), control: CGPoint(x: 2.8, y: 16.0))
      path.closeSubpath()
    }
  }
}
