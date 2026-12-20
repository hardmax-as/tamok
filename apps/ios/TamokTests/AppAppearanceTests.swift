import SwiftUI
@testable import Tamok
import Testing

/// Settings → Appearance: System is the default and unknown values fall back to it; Light and Dark pin the moods.
@Suite(.timeLimit(.minutes(5)))
struct AppAppearanceTests {
  @Test func systemIsTheDefaultAndPinsNothing() {
    #expect(AppAppearance.resolve("") == .system)
    #expect(AppAppearance.resolve("sepia") == .system)
    #expect(AppAppearance.system.colorScheme == nil)
  }

  @Test func lightIsDaggryAndDarkIsPolarnatt() {
    #expect(AppAppearance.resolve("light").colorScheme.map(Fjellglass.Mood.init) == .daggry)
    #expect(AppAppearance.resolve("dark").colorScheme.map(Fjellglass.Mood.init) == .polarnatt)
    #expect(AppAppearance.allCases.map(\.title) == ["System", "Light", "Dark"])
  }

  @Test func theProbeWritesTheTokenInSRGB() {
    var environment = EnvironmentValues()
    environment.colorScheme = .dark
    #expect(MoodProbe.hex(Palette.page.resolve(in: environment)) == "#0b1016")
    environment.colorScheme = .light
    #expect(MoodProbe.hex(Palette.page.resolve(in: environment)) == "#eef2f4")
  }
}
