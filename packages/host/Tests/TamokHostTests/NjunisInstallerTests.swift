import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

private enum NjunisTestFixtures {
  static let sampleDate = Date(timeIntervalSince1970: 1_795_708_800)
  static let validHash = "eb4b322092c4860b1979540afab189edc713b1477d56a369b13abba637f1e9c8"

  static func manifestJSON(size: Int = 50_057_556, sha256: String = validHash) -> Data {
    let text = """
    {
      "schema": 1, "version": "1.5.0", "channel": "stable", "platform": "macos", "arch": "arm64",
      "url": "https://releases.njunis.app/Njunis-1.5.0-arm64.dmg", "size": \(size), "sha256": "\(sha256)",
      "minimumSystemVersion": "14.8.7", "teamId": "\(NjunisInstallConstants.teamIdentifier)",
      "publishedAt": "2026-12-13T14:19:24.393Z"
    }
    """
    return Data(text.utf8)
  }

  typealias ArchiveDownload = @Sendable (URL, Int, URL) async throws -> (bytes: Int, sha256: String)
  typealias DMGVerify = @Sendable (URL, @escaping @Sendable () async -> Void) async throws -> URL

  static let defaultDownload: ArchiveDownload = { _, size, _ in (size, validHash) }
  static let defaultVerify: DMGVerify = { _, onInstalling in
    await onInstalling()
    return URL(filePath: "/Applications/Njunis.app")
  }

  static func baseDependencies(
    supported: Bool = true,
    supportReason: String? = nil,
    architecture: String = "arm64",
    findInstalledApp: @escaping @Sendable () -> URL? = { nil },
    probeHealthz: @escaping @Sendable () async -> NjunisHealthzResponse? = { nil },
    fetchManifest: @escaping @Sendable (URL) async throws -> Data = { _ in manifestJSON() },
    downloadArchive: @escaping ArchiveDownload = defaultDownload,
    verifyAndInstallDMG: @escaping DMGVerify = defaultVerify,
    openSetupCapture: @escaping @Sendable () async throws -> Void = {},
    enableIntegration: @escaping @Sendable () async throws -> Void = {},
    isIntegrationEnabled: @escaping @Sendable () async -> Bool = { false }
  ) -> NjunisInstaller.Dependencies {
    .init(
      platformSupport: { .init(supported: supported, reason: supportReason) },
      currentOSVersion: { "26.0.0" },
      architecture: { architecture },
      findInstalledApp: findInstalledApp,
      probeHealthz: probeHealthz,
      fetchManifest: fetchManifest,
      downloadArchive: downloadArchive,
      verifyAndInstallDMG: verifyAndInstallDMG,
      openSetupCapture: openSetupCapture,
      enableIntegration: enableIntegration,
      isIntegrationEnabled: isIntegrationEnabled,
      sleep: { _ in },
      now: { sampleDate },
      setupPollInterval: .milliseconds(1),
      maxSetupPolls: 5
    )
  }
}

/// Verified one-tap Njunis installer state machine and security gates (TAM-152).
@Suite(.timeLimit(.minutes(5)))
struct NjunisInstallerTests {
  @Test func freshInstallStreamsEveryVerifiedPhaseThenEnablesIntegrationAfterCaptureSetup() async {
    let state = Mutex((app: false, polls: 0, opened: false, enabled: false, phases: [NjunisInstallProgress.Phase]()))
    let installer = NjunisInstaller(dependencies: NjunisTestFixtures.baseDependencies(
      findInstalledApp: { state.withLock { $0.app ? URL(filePath: "/Applications/Njunis.app") : nil } },
      probeHealthz: {
        state.withLock { box -> NjunisHealthzResponse? in
          guard box.opened else { return nil }
          box.polls += 1
          let hook: NjunisCaptureStatus.HookState = box.polls >= 2 ? .installed : .missing
          return NjunisHealthzResponse(apiVersion: 1, version: "1.5.0", capture: .init(claudeHooks: hook, codex: true))
        }
      },
      verifyAndInstallDMG: { _, onInstalling in
        await onInstalling()
        state.withLock { $0.app = true }
        return URL(filePath: "/Applications/Njunis.app")
      },
      openSetupCapture: { state.withLock { $0.opened = true } },
      enableIntegration: { state.withLock { $0.enabled = true } },
      isIntegrationEnabled: { state.withLock { $0.enabled } }
    ))

    let initial = await installer.startInstall { progress in state.withLock { $0.phases.append(progress.phase) } }
    #expect(initial.phase == .checking)
    await installer.waitForCompletion()

    let final = await installer.currentStatus()
    #expect(final.phase == .connected && final.appInstalled && final.claudeHooksInstalled && final.integrationEnabled)
    let snapshot = state.withLock { $0 }
    #expect(snapshot.opened && snapshot.enabled)
    #expect(snapshot.phases == [.checking, .downloading, .verifying, .installing, .awaitingSetup, .connected])
  }

  @Test func installedAppSkipsDownloadAndOpensSetupDirectly() async {
    let state = Mutex((downloaded: false, opened: false, enabled: false, phases: [NjunisInstallProgress.Phase]()))
    let installer = NjunisInstaller(dependencies: NjunisTestFixtures.baseDependencies(
      findInstalledApp: { URL(filePath: "/Applications/Njunis.app") },
      probeHealthz: {
        state.withLock { box in
          box.opened ? NjunisHealthzResponse(apiVersion: 1, version: "1.5.0", capture: .init(claudeHooks: .installed))
            : nil
        }
      },
      fetchManifest: { _ in
        state.withLock { $0.downloaded = true }
        return NjunisTestFixtures.manifestJSON()
      },
      openSetupCapture: { state.withLock { $0.opened = true } },
      enableIntegration: { state.withLock { $0.enabled = true } },
      isIntegrationEnabled: { state.withLock { $0.enabled } }
    ))

    _ = await installer.startInstall { progress in state.withLock { $0.phases.append(progress.phase) } }
    await installer.waitForCompletion()

    let snapshot = state.withLock { $0 }
    #expect(!snapshot.downloaded && snapshot.opened && snapshot.enabled)
    #expect(snapshot.phases == [.checking, .awaitingSetup, .connected])
  }

  @Test func checksumMismatchStopsBeforeMountingOrCopying() async {
    let state = Mutex((mounted: false, opened: false, last: NjunisInstallProgress?.none))
    let installer = NjunisInstaller(dependencies: NjunisTestFixtures.baseDependencies(
      downloadArchive: { _, size, _ in (size, String(repeating: "f", count: 64)) },
      verifyAndInstallDMG: { _, _ in
        state.withLock { $0.mounted = true }
        return URL(filePath: "/Applications/Njunis.app")
      },
      openSetupCapture: { state.withLock { $0.opened = true } }
    ))

    _ = await installer.startInstall { progress in state.withLock { $0.last = progress } }
    await installer.waitForCompletion()

    let snapshot = state.withLock { $0 }
    #expect(!snapshot.mounted && !snapshot.opened && snapshot.last?.phase == .failed)
    #expect(snapshot.last?.message?.contains("SHA-256") == true)
  }

  @Test func signatureFailureStopsBeforeOpeningSetupOrEnabling() async {
    let state = Mutex((opened: false, enabled: false, last: NjunisInstallProgress?.none))
    let installer = NjunisInstaller(dependencies: NjunisTestFixtures.baseDependencies(
      verifyAndInstallDMG: { _, _ in throw NjunisInstallError.signatureInvalid("unexpected team id EVIL") },
      openSetupCapture: { state.withLock { $0.opened = true } },
      enableIntegration: { state.withLock { $0.enabled = true } },
      isIntegrationEnabled: { state.withLock { $0.enabled } }
    ))

    _ = await installer.startInstall { progress in state.withLock { $0.last = progress } }
    await installer.waitForCompletion()

    let snapshot = state.withLock { $0 }
    #expect(!snapshot.opened && !snapshot.enabled && snapshot.last?.phase == .failed)
    #expect(snapshot.last?.message?.contains("signature") == true)
  }

  @Test func intelMacReportsUnsupportedWithoutDownloading() async {
    let fetched = Mutex(false)
    let installer = NjunisInstaller(dependencies: NjunisTestFixtures.baseDependencies(
      supported: false,
      supportReason: "Njunis requires a Mac with Apple silicon.",
      architecture: "x86_64",
      fetchManifest: { _ in
        fetched.withLock { $0 = true }
        return NjunisTestFixtures.manifestJSON()
      }
    ))

    let initial = await installer.startInstall()
    #expect(initial.phase == .unsupported && initial.message?.contains("Apple silicon") == true)
    #expect(!fetched.withLock { $0 })
  }
}

/// CLI parsing, plist mount parsing, and WebSocket audit for Njunis installer (TAM-152).
@Suite(.timeLimit(.minutes(5)))
struct NjunisInstallerIntegrationTests {
  @Test func cliParsesNjunisIntegrationActionsAndJSONFlag() throws {
    #expect(try TamokCommandLine.parse(["integrations", "njunis", "status"]) == .njunis(.status, json: false))
    #expect(try TamokCommandLine.parse(["integrations", "njunis", "status", "--json"]) == .njunis(.status, json: true))
    #expect(
      try TamokCommandLine.parse(["integrations", "njunis", "install", "--json"]) == .njunis(.install, json: true)
    )
    #expect(try TamokCommandLine.parse(["integrations", "njunis", "open-setup"]) == .njunis(.openSetup, json: false))
    #expect(throws: TamokCommandLine.ParseError.self) {
      _ = try TamokCommandLine.parse(["integrations", "njunis", "enable", "--json"])
    }
  }

  #if os(macOS)
    @Test func parsesHdiutilPlistOutput() {
      let plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict><key>system-entities</key><array>
        <dict><key>dev-entry</key><string>/dev/disk17</string></dict>
        <dict><key>dev-entry</key><string>/dev/disk17s1</string>
          <key>mount-point</key><string>/private/tmp/njunis-mnt/dmg.abc</string></dict>
      </array></dict></plist>
      """
      let parsed = NjunisInstaller.parseHdiutilMount(Data(plist.utf8))
      #expect(parsed?.device == "/dev/disk17s1" && parsed?.mountPoint == "/private/tmp/njunis-mnt/dmg.abc")
    }
  #endif

  @Test func webSocketInstallNjunisIsAuditedAndStreamsProgress() async throws {
    let enabled = Mutex(false)
    let installer = NjunisInstaller.fixture(
      enableIntegration: { enabled.withLock { $0 = true } },
      isIntegrationEnabled: { enabled.withLock { $0 } }
    )
    let host = try await TestHost.start(njunisReachable: true, njunisInstaller: installer)
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }

    try await client.send(.readNjunisInstallStatus(requestId: "ns1"))
    let readProgress = try await client.receive { frame -> NjunisInstallProgress? in
      guard case let .njunisInstallProgress(progress) = frame else { return nil }
      return progress
    }
    #expect(try await client.receive { $0.writeResult("ns1") } == nil)
    let initialAudit = await host.runtime.audit.entries()
    #expect(readProgress.claudeHooksInstalled && initialAudit.isEmpty)

    try await client.send(.installNjunis(requestId: "ni1"))
    let firstProgress = try await client.receive { frame -> NjunisInstallProgress? in
      guard case let .njunisInstallProgress(progress) = frame else { return nil }
      return progress
    }
    let validPhases: [NjunisInstallProgress.Phase] = [.checking, .connected]
    #expect(validPhases.contains(firstProgress.phase))
    #expect(try await client.receive { $0.writeResult("ni1") } == nil)

    let audit = await host.runtime.audit.entries()
    let hasInstallAudit = audit.contains { $0.kind == .installNjunis && $0.detail == "njunis" && $0.result == "ok" }
    #expect(hasInstallAudit)
  }
}
