import SwiftUI
import TamokClient

/// Signal strength is legible by bar height and count, including without colour.
struct LinkQualityMark: View {
  let quality: HostLinkQuality
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if let label = quality.label {
      let bars = quality == .poor ? 1 : (quality == .moderate ? 2 : 3)
      HStack(alignment: .bottom, spacing: 1.5) {
        ForEach(1 ... 3, id: \.self) { level in
          Capsule().frame(width: 3, height: CGFloat(level * 3 + 2))
            .opacity(level <= bars ? 1 : 0.22)
        }
      }
      .foregroundStyle(quality == .poor ? amber : Palette.inkSecondary)
      .accessibilityLabel(label)
    }
  }

  private var amber: Color {
    scheme == .dark ? Color(red: 0.99, green: 0.76, blue: 0.36) : Color(red: 0.52, green: 0.32, blue: 0)
  }
}
