import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The onboarding (TAM-50): when it shows, how its steps move, the QR link and "waiting for your Mac…".
@Suite(.timeLimit(.minutes(5)))
struct OnboardingTests {
  func defaults() -> UserDefaults {
    UserDefaults(suiteName: "tamok-onboarding-\(UUID().uuidString)") ?? .standard
  }

  /// Never the real Keychain: an in-memory legacy store (migrated at launch) and record store.
  func appModel(_ legacy: HostCredentials? = nil, defaults: UserDefaults? = nil) -> AppModel {
    AppModel(
      credentialStore: InMemoryCredentialStore(legacy), hostStore: InMemoryHostRecordStore(),
      defaults: defaults ?? self.defaults()
    )
  }

  func credentials() throws -> HostCredentials {
    let endpoint = try HostEndpoint(userInput: "mac.example.ts.net")
    return HostCredentials(endpoint: endpoint, deviceId: "d", token: "t", hostName: "mac")
  }

  @Test func showsOnFirstLaunchOnlyWhileNothingIsPaired() throws {
    #expect(appModel().isOnboarding)
    let paired = try appModel(credentials())
    #expect(!paired.isOnboarding, "a paired phone goes straight to the inbox")
    let demo = defaults()
    demo.set(true, forKey: AppModel.demoDefaultsKey)
    #expect(!appModel(defaults: demo).isOnboarding)
  }

  @Test func theDemoLeavesItAndUnpairingBringsItBack() throws {
    let model = appModel()
    model.startDemo()
    #expect(!model.isOnboarding && model.isDemo)
    model.stopDemo()
    #expect(model.isOnboarding && model.onboardingStart == .welcome)

    let paired = try appModel(credentials())
    paired.unpair()
    #expect(paired.isOnboarding)
    let e2e = try appModel(credentials())
    e2e.unpair(showOnboarding: false)
    #expect(!e2e.isOnboarding, "the E2E launch path pairs again at once")
  }

  @Test func pairAnotherMachineStartsAtTheInstallStepAndCanBeCancelled() throws {
    let model = try appModel(credentials())
    model.pairAnotherMachine()
    #expect(model.isOnboarding && model.onboardingStart == .install)
    model.cancelOnboarding()
    #expect(!model.isOnboarding && model.isPaired, "every machine stays paired")
  }

  @Test func theOnboardingsOwnDemoKeepsGoingAfterPairing() {
    let model = appModel()
    model.startDemo(keepOnboarding: true)
    #expect(model.isOnboarding && model.isDemo)
    model.finishOnboarding()
    #expect(!model.isOnboarding)
  }

  @Test func stepsMoveForwardAndBackOnlyBeforePairing() {
    let onboarding = OnboardingModel(start: .welcome, usesDemoHost: false) { _ in false }
    onboarding.advance()
    #expect(onboarding.step == .install)
    onboarding.advance()
    onboarding.back()
    #expect(onboarding.step == .install)
    onboarding.go(to: .notifications)
    onboarding.back()
    #expect(onboarding.step == .notifications, "no way back to pairing once paired")
    let another = OnboardingModel(start: .install, usesDemoHost: false) { _ in false }
    #expect(another.steps.first == .install)
    another.back()
    #expect(another.step == .install)
    onboarding.stop()
  }

  @Test func aScannedPairingLinkFillsBothFieldsAndAnythingElseIsIgnored() {
    let onboarding = OnboardingModel(start: .pair, usesDemoHost: false) { _ in false }
    #expect(!onboarding.useScanned("https://evil.example/pair?host=x&code=y"))
    #expect(onboarding.hostInput.isEmpty)
    #expect(onboarding.useScanned("tamok://pair?host=https://mac.tail0.ts.net:8443&code=ABCD2345"))
    #expect(onboarding.hostInput == "https://mac.tail0.ts.net:8443" && onboarding.code == "ABCD2345")
  }

  @Test func waitsForTheMacUntilItAnswers() async {
    let answers = Answers()
    let onboarding = OnboardingModel(start: .install, usesDemoHost: false) { _ in await answers.next() }
    #expect(onboarding.reachability == .idle)
    onboarding.hostInput = "mac.tail0.ts.net:8443"
    #expect(onboarding.reachability == .waiting)
    var reachable = false
    for _ in 0 ..< 400 where !reachable {
      try? await Task.sleep(for: .milliseconds(20))
      reachable = onboarding.reachability == .reachable
    }
    #expect(reachable, "found after the host starts answering")
    #expect(await answers.calls >= 2, "it asked again while waiting")
    onboarding.hostInput = "not a url"
    #expect(onboarding.reachability == .idle)
    onboarding.stop()
  }

  @Test func njunisStepIsOptionalLastStepAndHostSettingsModelInstallsOverDemoHost() async {
    let onboarding = OnboardingModel(start: .today, usesDemoHost: true) { _ in true }
    onboarding.advance()
    #expect(onboarding.step == .njunis)
    onboarding.stop()

    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(store: store, deviceId: "demo-device", makeTransport: host.transportFactory())
    await connection.start()
    defer { Task { await connection.stop() } }
    for _ in 0 ..< 100 where !store.connection.isLive {
      try? await Task.sleep(for: .milliseconds(20))
    }
    let client = ConnectionHostClient(connection: connection)
    let settingsModel = HostSettingsModel(store: store, client: client)
    await settingsModel.load()
    #expect(settingsModel.canInstallNjunis)
    await settingsModel.loadNjunisStatus()
    #expect(settingsModel.njunisProgress?.phase == .idle)
    await settingsModel.installNjunis()
    #expect(settingsModel.njunisProgress?.phase == .connected)
    #expect(settingsModel.settings?.njunisEnabled == true)
  }
}

/// The host does not answer the first time, then does.
private actor Answers {
  private(set) var calls = 0
  func next() -> Bool {
    calls += 1
    return calls >= 2
  }
}
