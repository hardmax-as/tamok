import SwiftUI

/// Adaptive diff palette tuned for Tamokdalen, Dark, Light, and Reduce Transparency.
enum DiffInspectorPalette {
  static func addedAccent(colorScheme: ColorScheme) -> Color {
    if colorScheme == .light {
      return Color(red: 0.08, green: 0.48, blue: 0.22)
    }
    return Color(red: 0.44, green: 0.90, blue: 0.58)
  }

  static func removedAccent(colorScheme: ColorScheme) -> Color {
    if colorScheme == .light {
      return Color(red: 0.70, green: 0.14, blue: 0.16)
    }
    return Color(red: 0.98, green: 0.50, blue: 0.50)
  }

  static func statusColor(_ status: WorktreeDiffStatus, colorScheme: ColorScheme) -> Color {
    switch status {
    case .added, .untracked:
      return addedAccent(colorScheme: colorScheme)
    case .deleted:
      return removedAccent(colorScheme: colorScheme)
    case .modified:
      if colorScheme == .light {
        return Color(red: 0.64, green: 0.44, blue: 0.02)
      }
      return Color(red: 0.96, green: 0.78, blue: 0.30)
    case .renamed:
      if colorScheme == .light {
        return Color(red: 0.24, green: 0.42, blue: 0.68)
      }
      return Color(red: 0.56, green: 0.78, blue: 0.98)
    }
  }

  static func markerColor(_ kind: WorktreeDiffLine.Kind, colorScheme: ColorScheme) -> Color {
    switch kind {
    case .added: addedAccent(colorScheme: colorScheme)
    case .removed: removedAccent(colorScheme: colorScheme)
    default: .secondary
    }
  }

  static func rowBackground(
    _ kind: WorktreeDiffLine.Kind, colorScheme: ColorScheme, reduceTransparency: Bool
  ) -> Color {
    let dark = colorScheme != .light
    switch kind {
    case .added:
      if dark {
        return Color(red: 0.14, green: 0.58, blue: 0.30).opacity(reduceTransparency ? 0.28 : 0.22)
      }
      return Color(red: 0.12, green: 0.56, blue: 0.26).opacity(reduceTransparency ? 0.20 : 0.14)
    case .removed:
      if dark {
        return Color(red: 0.78, green: 0.20, blue: 0.22).opacity(reduceTransparency ? 0.28 : 0.22)
      }
      return Color(red: 0.76, green: 0.16, blue: 0.18).opacity(reduceTransparency ? 0.18 : 0.13)
    case .hunk:
      let base: Color = dark ? .white : .black
      return base.opacity(reduceTransparency ? 0.10 : 0.07)
    case .context, .meta:
      return .clear
    }
  }

  static func codeSurface(colorScheme: ColorScheme, reduceTransparency: Bool) -> Color {
    if colorScheme == .light {
      return Color.white.opacity(reduceTransparency ? 0.78 : 0.46)
    }
    return Color.black.opacity(reduceTransparency ? 0.34 : 0.22)
  }

  static func chromeBarBackground(colorScheme: ColorScheme, reduceTransparency: Bool) -> Color {
    if colorScheme == .light {
      return Color.black.opacity(reduceTransparency ? 0.06 : 0.04)
    }
    return Color.black.opacity(reduceTransparency ? 0.24 : 0.16)
  }
}
