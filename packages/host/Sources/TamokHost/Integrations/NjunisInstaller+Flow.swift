import Foundation
import TamokProtocol

extension NjunisInstaller {
  func resolveStaticStatus(
    support: PlatformSupport,
    appInstalled: Bool,
    healthz: NjunisHealthzResponse?,
    integrationEnabled: Bool
  ) async -> NjunisInstallProgress {
    let now = dependencies.now()
    let daemonReachable = healthz != nil
    if !support.supported, !appInstalled, !daemonReachable {
      return NjunisInstallProgress(
        phase: .unsupported, appInstalled: false, daemonReachable: false, claudeHooksInstalled: false,
        integrationEnabled: integrationEnabled, version: nil,
        message: support.reason ?? "Njunis requires macOS on Apple silicon.", updatedAt: now
      )
    }
    if healthz?.isClaudeCaptureInstalled == true {
      var enabled = integrationEnabled
      if latest?.phase == .awaitingSetup, !enabled, await (try? dependencies.enableIntegration()) != nil {
        enabled = true
      }
      return NjunisInstallProgress(
        phase: enabled ? .connected : .idle, appInstalled: true, daemonReachable: true,
        claudeHooksInstalled: true, integrationEnabled: enabled,
        version: healthz?.version ?? latest?.version,
        message: enabled
          ? "Njunis is connected."
          : "Njunis is running on this Mac. Turn it on to show earnings.",
        updatedAt: now
      )
    }
    if latest?.phase == .awaitingSetup {
      return NjunisInstallProgress(
        phase: .awaitingSetup, appInstalled: appInstalled, daemonReachable: daemonReachable,
        claudeHooksInstalled: false, integrationEnabled: integrationEnabled,
        version: healthz?.version ?? latest?.version,
        message: "Confirm capture setup in the Njunis window on your Mac.", updatedAt: now
      )
    }
    return NjunisInstallProgress(
      phase: .idle, appInstalled: appInstalled, daemonReachable: daemonReachable,
      claudeHooksInstalled: false, integrationEnabled: integrationEnabled, version: healthz?.version,
      message: appInstalled
        ? "Njunis is installed. Open Njunis setup to enable capture."
        : "Not installed on this Mac.",
      updatedAt: now
    )
  }

  func runFlow() async {
    defer {
      observers.removeAll()
      activeTask = nil
    }
    var appInstalled = dependencies.findInstalledApp() != nil
    let healthz = await dependencies.probeHealthz()
    var version = healthz?.version
    if healthz?.isClaudeCaptureInstalled == true {
      await finishConnected(appInstalled: true, version: version)
      return
    }
    if !appInstalled {
      guard let installedVersion = await installArchiveOrReportFailure(currentVersion: version) else { return }
      version = installedVersion
      appInstalled = true
    }
    await openSetupAndPoll(appInstalled: appInstalled, daemonReachable: healthz != nil, version: version)
  }

  private func installArchiveOrReportFailure(currentVersion: String?) async -> String? {
    do {
      return try await downloadVerifyAndInstall()
    } catch let error as NjunisInstallError {
      let enabled = await dependencies.isIntegrationEnabled()
      await publish(NjunisInstallProgress(
        phase: Self.failurePhase(for: error), appInstalled: false, daemonReachable: false,
        claudeHooksInstalled: false, integrationEnabled: enabled,
        version: currentVersion, message: error.userMessage, updatedAt: dependencies.now()
      ))
      return nil
    } catch {
      let enabled = await dependencies.isIntegrationEnabled()
      await publish(NjunisInstallProgress(
        phase: .failed, appInstalled: false, daemonReachable: false, claudeHooksInstalled: false,
        integrationEnabled: enabled, version: currentVersion,
        message: "Could not install Njunis on this Mac.", updatedAt: dependencies.now()
      ))
      return nil
    }
  }

  private static func failurePhase(for error: NjunisInstallError) -> NjunisInstallProgress.Phase {
    guard case let .manifestInvalid(manifestError) = error else { return .failed }
    switch manifestError {
    case .unsupportedOSVersion, .unsupportedArchitecture, .unsupportedPlatform: return .unsupported
    default: return .failed
    }
  }

  private func openSetupAndPoll(appInstalled: Bool, daemonReachable: Bool, version: String?) async {
    let enabled = await dependencies.isIntegrationEnabled()
    do {
      try await dependencies.openSetupCapture()
    } catch {
      await publish(NjunisInstallProgress(
        phase: .failed, appInstalled: appInstalled, daemonReachable: daemonReachable, claudeHooksInstalled: false,
        integrationEnabled: enabled, version: version,
        message: NjunisInstallError.openSetupFailed.userMessage, updatedAt: dependencies.now()
      ))
      return
    }
    await publish(NjunisInstallProgress(
      phase: .awaitingSetup, appInstalled: appInstalled, daemonReachable: daemonReachable,
      claudeHooksInstalled: false, integrationEnabled: enabled,
      version: version, message: "Confirm capture setup in the Njunis window on your Mac.",
      updatedAt: dependencies.now()
    ))
    for _ in 0 ..< max(1, dependencies.maxSetupPolls) {
      if Task.isCancelled {
        return
      }
      do { try await dependencies.sleep(dependencies.setupPollInterval) } catch { return }
      if let polled = await dependencies.probeHealthz(), polled.isClaudeCaptureInstalled {
        await finishConnected(appInstalled: true, version: polled.version ?? version)
        return
      }
    }
  }

  private func downloadVerifyAndInstall() async throws -> String {
    let (manifest, archiveURL) = try await fetchValidatedManifest()
    let enabled = await dependencies.isIntegrationEnabled()
    await publish(NjunisInstallProgress(
      phase: .downloading, appInstalled: false, daemonReachable: false, claudeHooksInstalled: false,
      integrationEnabled: enabled, version: manifest.version,
      message: "Downloading Njunis \(manifest.version)…", updatedAt: dependencies.now()
    ))
    let tempDir = FileManager.default.temporaryDirectory
      .appending(path: "tamok-njunis-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let dmgURL = tempDir.appending(path: "Njunis.dmg")
    try await downloadAndVerifyHash(archiveURL: archiveURL, manifest: manifest, destination: dmgURL)
    await publish(NjunisInstallProgress(
      phase: .verifying, appInstalled: false, daemonReachable: false, claudeHooksInstalled: false,
      integrationEnabled: enabled, version: manifest.version,
      message: "Verifying signature and notarization…", updatedAt: dependencies.now()
    ))
    _ = try await dependencies.verifyAndInstallDMG(dmgURL) { [weak self] in
      guard let self else { return }
      await publishInstalling(version: manifest.version, integrationEnabled: enabled)
    }
    return manifest.version
  }

  private func fetchValidatedManifest() async throws -> (NjunisReleaseManifest, URL) {
    guard let manifestURL = URL(string: NjunisInstallConstants.manifestURLString) else {
      throw NjunisInstallError.manifestFetchFailed
    }
    let manifestData: Data
    do {
      manifestData = try await dependencies.fetchManifest(manifestURL)
    } catch let error as NjunisInstallError {
      throw error
    } catch {
      throw NjunisInstallError.manifestFetchFailed
    }
    guard manifestData.count <= NjunisInstallConstants.maxManifestBytes,
          let manifest = try? JSONDecoder().decode(NjunisReleaseManifest.self, from: manifestData)
    else { throw NjunisInstallError.manifestFetchFailed }
    do {
      let archiveURL = try manifest.validate(
        currentOSVersion: dependencies.currentOSVersion(), architecture: dependencies.architecture()
      )
      return (manifest, archiveURL)
    } catch {
      throw NjunisInstallError.manifestInvalid(error)
    }
  }

  private func downloadAndVerifyHash(
    archiveURL: URL,
    manifest: NjunisReleaseManifest,
    destination: URL
  ) async throws {
    let downloaded: (bytes: Int, sha256: String)
    do {
      downloaded = try await dependencies.downloadArchive(archiveURL, manifest.size, destination)
    } catch let error as NjunisInstallError {
      throw error
    } catch {
      throw NjunisInstallError.downloadFailed
    }
    guard downloaded.bytes == manifest.size else {
      throw NjunisInstallError.sizeMismatch(expected: manifest.size, actual: downloaded.bytes)
    }
    guard downloaded.sha256.lowercased() == manifest.sha256.lowercased() else {
      throw NjunisInstallError.checksumMismatch
    }
  }

  private func publishInstalling(version: String, integrationEnabled: Bool) async {
    await publish(NjunisInstallProgress(
      phase: .installing, appInstalled: false, daemonReachable: false, claudeHooksInstalled: false,
      integrationEnabled: integrationEnabled, version: version,
      message: "Copying verified Njunis.app to Applications…", updatedAt: dependencies.now()
    ))
  }

  private func finishConnected(appInstalled: Bool, version: String?) async {
    var integrationEnabled = await dependencies.isIntegrationEnabled()
    if !integrationEnabled {
      do {
        try await dependencies.enableIntegration()
        integrationEnabled = true
      } catch {
        await publish(NjunisInstallProgress(
          phase: .failed, appInstalled: appInstalled, daemonReachable: true, claudeHooksInstalled: true,
          integrationEnabled: false, version: version,
          message: NjunisInstallError.enableFailed.userMessage, updatedAt: dependencies.now()
        ))
        return
      }
    }
    await publish(NjunisInstallProgress(
      phase: .connected, appInstalled: appInstalled, daemonReachable: true, claudeHooksInstalled: true,
      integrationEnabled: integrationEnabled, version: version,
      message: "Njunis is installed and connected.", updatedAt: dependencies.now()
    ))
  }

  func publish(_ progress: NjunisInstallProgress) async {
    latest = progress
    let currentObservers = Array(observers.values)
    for observer in currentObservers {
      await observer(progress)
    }
  }
}
