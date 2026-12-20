import Foundation
import Synchronization
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Workspace Njunis onboarding dismissal, streaming progress, and Settings toggle (TAM-152).
@Suite(.timeLimit(.minutes(5)))
struct NjunisIntegrationTests {
  nonisolated static let now = Date(timeIntervalSince1970: 1_795_708_800)

  private func makeDefaults() throws -> (UserDefaults, String) {
    let suite = "tamok.njunis.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (defaults, suite)
  }

  @Test func dismissingOnboardingPersistsAndSuppressesFuturePrompts() throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let first = NjunisIntegrationModel(
      defaults: defaults,
      actions: .init(
        readStatus: { nil },
        runInstall: { _ in nil },
        openSetup: { nil },
        setEnabled: { _ in true }
      )
    )
    #expect(first.shouldOfferInOnboarding)
    first.dismissOnboarding()
    #expect(!first.shouldOfferInOnboarding)

    let reopened = NjunisIntegrationModel(
      defaults: defaults,
      actions: .init(
        readStatus: { nil },
        runInstall: { _ in nil },
        openSetup: { nil },
        setEnabled: { _ in true }
      )
    )
    #expect(reopened.onboardingDismissed)
    #expect(!reopened.shouldOfferInOnboarding)
  }

  @Test func alreadyConnectedOrUnsupportedSkipsOnboardingStep() async throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let connected = NjunisInstallProgress(
      phase: .connected, appInstalled: true, daemonReachable: true,
      claudeHooksInstalled: true, integrationEnabled: true, version: "1.5.0",
      message: "Njunis is connected.", updatedAt: Self.now
    )
    let connectedModel = NjunisIntegrationModel(
      defaults: defaults,
      actions: .init(
        readStatus: { connected },
        runInstall: { _ in connected },
        openSetup: { connected },
        setEnabled: { _ in true }
      )
    )
    await connectedModel.refresh()
    #expect(!connectedModel.shouldOfferInOnboarding)

    let unsupported = NjunisInstallProgress(
      phase: .unsupported, appInstalled: false, daemonReachable: false,
      claudeHooksInstalled: false, integrationEnabled: false,
      message: "Njunis requires a Mac with Apple silicon.", updatedAt: Self.now
    )
    let intelModel = NjunisIntegrationModel(
      defaults: defaults,
      actions: .init(
        readStatus: { unsupported },
        runInstall: { _ in unsupported },
        openSetup: { nil },
        setEnabled: { _ in false }
      )
    )
    await intelModel.refresh()
    #expect(!intelModel.shouldOfferInOnboarding)
  }

  @Test func startInstallStreamsEveryProgressTransitionAndTogglePersists() async throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let enabledBox = Mutex(false)
    let connected = NjunisInstallProgress(
      phase: .connected, appInstalled: true, daemonReachable: true,
      claudeHooksInstalled: true, integrationEnabled: true, version: "1.5.0",
      message: "Njunis is installed and connected.", updatedAt: Self.now
    )
    let model = NjunisIntegrationModel(
      defaults: defaults,
      actions: .init(
        readStatus: {
          let on = enabledBox.withLock { $0 }
          return NjunisInstallProgress(
            phase: on ? .connected : .idle, appInstalled: true, daemonReachable: true,
            claudeHooksInstalled: true, integrationEnabled: on, version: "1.5.0",
            message: on ? "Njunis is connected." : "Turn it on to show earnings.", updatedAt: Self.now
          )
        },
        runInstall: { emit in
          for phase in [
            NjunisInstallProgress.Phase.checking, .downloading, .verifying, .installing, .awaitingSetup,
          ] {
            await emit(NjunisInstallProgress(
              phase: phase, appInstalled: phase == .awaitingSetup, daemonReachable: false,
              claudeHooksInstalled: false, integrationEnabled: false, version: "1.5.0",
              message: phase.rawValue, updatedAt: Self.now
            ))
          }
          enabledBox.withLock { $0 = true }
          await emit(connected)
          return connected
        },
        openSetup: { connected },
        setEnabled: { flag in
          enabledBox.withLock { $0 = flag }
          return true
        }
      )
    )

    model.startInstall()
    for _ in 0 ..< 50 where model.progress?.phase != .connected {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.progress?.phase == .connected)
    #expect(model.progress?.integrationEnabled == true)

    await model.setEnabled(false)
    #expect(model.progress?.integrationEnabled == false)
    #expect(model.progress?.phase == .idle)
  }

  @Test func decodeProgressLineParsesValidWireJSONAndIgnoresGarbage() throws {
    let sample = NjunisInstallProgress(
      phase: .verifying, appInstalled: false, daemonReachable: false,
      claudeHooksInstalled: false, integrationEnabled: false, version: "1.5.0",
      message: "Verifying signature and notarization…", updatedAt: Self.now
    )
    let encoded = try #require(String(bytes: WireCoding.wireEncoder().encode(sample), encoding: .utf8))
    #expect(NjunisIntegrationModel.decodeProgressLine(encoded) == sample)
    #expect(NjunisIntegrationModel.decodeProgressLine("not json") == nil)
    #expect(NjunisIntegrationModel.decodeProgressLine("   \n") == nil)
  }
}
