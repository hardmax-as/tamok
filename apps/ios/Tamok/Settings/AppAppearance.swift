import SwiftUI

/// Settings → Appearance: follow the system (the default), or always Daggry (light) or Polarnatt (dark).
/// Remembered per device in `UserDefaults` and applied with `.preferredColorScheme` at the root, so every
/// screen, sheet, palette token and both glass scenes follow it.
nonisolated enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
  case system
  case light
  case dark

  static let storageKey = "appearance"

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .system: "System"
    case .light: "Light"
    case .dark: "Dark"
    }
  }

  /// Nil follows the system.
  var colorScheme: ColorScheme? {
    switch self {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }

  /// A stored value, or System for anything unknown.
  static func resolve(_ stored: String) -> AppAppearance {
    AppAppearance(rawValue: stored) ?? .system
  }
}

/// UI tests only (Debug): an invisible element that reports the mood a glass scene draws with and the
/// resolved page token, so a test can check that both follow the appearance. Nothing in Release.
struct MoodProbe: View {
  let id: String
  let mood: Fjellglass.Mood
  @Environment(\.self) private var environment

  var body: some View {
    #if DEBUG
      Color.clear
        .frame(width: 1, height: 1)
        .accessibilityElement()
        .accessibilityLabel("Mood")
        .accessibilityValue("\(mood.rawValue) \(Self.hex(Palette.page.resolve(in: environment)))")
        .accessibilityIdentifier(id)
        .allowsHitTesting(false)
    #else
      EmptyView()
    #endif
  }

  /// `#rrggbb` in sRGB (`Color.Resolved`'s own components are linear).
  nonisolated static func hex(_ color: Color.Resolved) -> String {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let components = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
          components.count >= 3
    else { return "?" }
    let channels = components.prefix(3).map { Int((min(1, max(0, $0)) * 255).rounded()) }
    return "#" + channels.map { String(format: "%02x", $0) }.joined()
  }
}
