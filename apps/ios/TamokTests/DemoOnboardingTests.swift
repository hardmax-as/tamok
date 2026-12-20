import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct DemoOnboardingTests {
  @Test func previewOwnsItsPreferencesAndOnlyConnectsToTheDemo() async throws {
    let preview = try #require(DemoOnboardingSession())
    defer { preview.stop() }
    #expect(preview.model.isOnboarding)
    #expect(preview.model.records.isEmpty)
    #expect(preview.defaults !== UserDefaults.standard)
    await preview.push.refreshAuthorization()
    #expect(preview.push.authorization == .allowed)
    #expect(preview.push.deviceToken == nil)

    preview.model.startDemo(keepOnboarding: true)
    let host = try #require(preview.model.onboardingHost)
    for _ in 0 ..< 100 where !host.store.connection.isLive {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(preview.model.isDemo && preview.model.isOnboarding)
    let settings = HostSettingsModel(store: host.store, client: host.client)
    await settings.load()
    #expect(settings.settings?.hostName == host.name)
    await settings.set(HostSettingKey.pushDone, true)
    #expect(settings.error == nil)
    #expect(settings.settings?.pushDone == true)
    preview.defaults.set("limits", forKey: "todayCardPage")
    preview.model.finishOnboarding()
    #expect(!preview.model.isOnboarding)
    preview.stop()
    #expect(preview.defaults.string(forKey: "todayCardPage") == nil)
    #expect(preview.model.hosts.isEmpty)
  }
}
