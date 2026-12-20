import SwiftUI
@testable import Tamok
@testable import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct OnboardingSnapshotTests {
  @Test(arguments: OnboardingStep.allCases, TamokSnapshot.Appearance.allCases)
  func step(_ step: OnboardingStep, appearance: TamokSnapshot.Appearance) async throws {
    try await snapshot(OnboardingView(start: step, usesDemoHost: true), named: step.id, appearance: appearance)
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func settings(appearance: TamokSnapshot.Appearance) async throws {
    try await snapshot(SettingsView(), named: "settings", appearance: appearance)
  }

  private func snapshot(
    _ content: some View, named name: String, appearance: TamokSnapshot.Appearance, testName: String = #function
  ) async throws {
    let suite = "onboarding-snapshot-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("today", forKey: "todayCardPage")
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: InMemoryHostRecordStore(),
      defaults: defaults, pushKeys: nil
    )
    let store = HostStore()
    store.apply(.settings(DemoScript.hostSettings(at: Date(timeIntervalSince1970: 0))))
    let connection = HostConnection(store: store, deviceId: "fixture", makeTransport: DemoHost().transportFactory())
    model.setHosts([HostLink(id: "fixture", record: nil, demoProfile: .laptop, store: store, connection: connection)])
    model.setDemo(true)
    let push = PushCoordinator(center: FakeNotificationCenter(), defaults: defaults, registrationEnabled: false)
    await push.refreshAuthorization()
    let view = content
      .font(.hanken(.body)).tint(Palette.ink)
      .environment(model).environment(push)
      .environment(\._accessibilityReduceMotion, true)
      .defaultAppStorage(defaults)
    TamokSnapshot.assert(
      view, named: "\(name)-\(appearance.rawValue)", appearance: appearance, height: 800, testName: testName
    )
  }
}
