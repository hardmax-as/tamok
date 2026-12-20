import Foundation
import TamokProtocol

/// Errors thrown internally by `NjunisInstaller` steps, converted to clear user-facing messages.
public enum NjunisInstallError: Error, Equatable, Sendable {
  case manifestFetchFailed
  case manifestInvalid(NjunisReleaseManifest.ValidationError)
  case downloadFailed
  case sizeMismatch(expected: Int, actual: Int)
  case checksumMismatch
  case mountFailed
  case appBundleMissing
  case signatureInvalid(String)
  case notarizationFailed
  case installCopyFailed(String)
  case openSetupFailed
  case enableFailed

  public var userMessage: String {
    switch self {
    case .manifestFetchFailed:
      "Could not reach releases.njunis.app to check the latest Njunis release."
    case let .manifestInvalid(error):
      error.userMessage
    case .downloadFailed:
      "Could not download the Njunis release archive."
    case .sizeMismatch:
      "The downloaded Njunis archive did not match the expected size."
    case .checksumMismatch:
      "The downloaded Njunis archive failed SHA-256 verification."
    case .mountFailed:
      "Could not mount the downloaded Njunis disk image."
    case .appBundleMissing:
      "The Njunis disk image did not contain a valid Njunis.app bundle."
    case let .signatureInvalid(detail):
      "Njunis failed code-signature verification (\(detail))."
    case .notarizationFailed:
      "Njunis failed Apple notarization verification."
    case let .installCopyFailed(detail):
      "Could not copy Njunis.app into Applications (\(detail))."
    case .openSetupFailed:
      "Could not open Njunis's capture setup window on this Mac."
    case .enableFailed:
      "Njunis was set up, but Tamok could not save njunis.enabled in config.json."
    }
  }
}

/// Verified one-tap installer and setup monitor for Njunis (TAM-152).
///
/// Follows Njunis's public install contract (`docs/API.md`): checks whether `no.hardmax.njunis` is present,
/// verifies the schema-1 release manifest, byte count, SHA-256, Developer ID signature (`QS22KUQ4QT`), and
/// notarization before copying `Njunis.app`, opens `njunis://setup-capture` for user confirmation, and polls
/// `GET http://127.0.0.1:<port>/healthz` until `capture.claudeHooks == "installed"`.
public actor NjunisInstaller {
  public struct PlatformSupport: Sendable, Equatable {
    public var supported: Bool
    public var reason: String?

    public init(supported: Bool, reason: String? = nil) {
      self.supported = supported
      self.reason = reason
    }
  }

  public struct Dependencies: Sendable {
    public var platformSupport: @Sendable () -> PlatformSupport
    public var currentOSVersion: @Sendable () -> String
    public var architecture: @Sendable () -> String
    public var findInstalledApp: @Sendable () -> URL?
    public var probeHealthz: @Sendable () async -> NjunisHealthzResponse?
    public var fetchManifest: @Sendable (URL) async throws -> Data
    public var downloadArchive: @Sendable (URL, Int, URL) async throws -> (bytes: Int, sha256: String)
    public var verifyAndInstallDMG: @Sendable (URL, @escaping @Sendable () async -> Void) async throws -> URL
    public var openSetupCapture: @Sendable () async throws -> Void
    public var enableIntegration: @Sendable () async throws -> Void
    public var isIntegrationEnabled: @Sendable () async -> Bool
    public var sleep: @Sendable (Duration) async throws -> Void
    public var now: @Sendable () -> Date
    public var setupPollInterval: Duration
    public var maxSetupPolls: Int

    public init(
      platformSupport: @escaping @Sendable () -> PlatformSupport,
      currentOSVersion: @escaping @Sendable () -> String,
      architecture: @escaping @Sendable () -> String,
      findInstalledApp: @escaping @Sendable () -> URL?,
      probeHealthz: @escaping @Sendable () async -> NjunisHealthzResponse?,
      fetchManifest: @escaping @Sendable (URL) async throws -> Data,
      downloadArchive: @escaping @Sendable (URL, Int, URL) async throws -> (bytes: Int, sha256: String),
      verifyAndInstallDMG: @escaping @Sendable (URL, @escaping @Sendable () async -> Void) async throws -> URL,
      openSetupCapture: @escaping @Sendable () async throws -> Void,
      enableIntegration: @escaping @Sendable () async throws -> Void,
      isIntegrationEnabled: @escaping @Sendable () async -> Bool,
      sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
      now: @escaping @Sendable () -> Date = { Date() },
      setupPollInterval: Duration = .seconds(1),
      maxSetupPolls: Int = 300
    ) {
      self.platformSupport = platformSupport
      self.currentOSVersion = currentOSVersion
      self.architecture = architecture
      self.findInstalledApp = findInstalledApp
      self.probeHealthz = probeHealthz
      self.fetchManifest = fetchManifest
      self.downloadArchive = downloadArchive
      self.verifyAndInstallDMG = verifyAndInstallDMG
      self.openSetupCapture = openSetupCapture
      self.enableIntegration = enableIntegration
      self.isIntegrationEnabled = isIntegrationEnabled
      self.sleep = sleep
      self.now = now
      self.setupPollInterval = setupPollInterval
      self.maxSetupPolls = maxSetupPolls
    }
  }

  let dependencies: Dependencies
  var latest: NjunisInstallProgress?
  var activeTask: Task<Void, Never>?
  var observers: [UUID: @Sendable (NjunisInstallProgress) async -> Void] = [:]

  public init(dependencies: Dependencies) {
    self.dependencies = dependencies
  }

  /// Read-only inspection of current Njunis install and capture state on this host.
  public func currentStatus() async -> NjunisInstallProgress {
    if let latest, latest.isInProgress {
      return latest
    }
    let support = dependencies.platformSupport()
    let appInstalled = dependencies.findInstalledApp() != nil
    let healthz = await dependencies.probeHealthz()
    let integrationEnabled = await dependencies.isIntegrationEnabled()
    let progress = await resolveStaticStatus(
      support: support,
      appInstalled: appInstalled,
      healthz: healthz,
      integrationEnabled: integrationEnabled
    )
    latest = progress
    return progress
  }

  /// Starts or attaches to the verified install-and-connect flow, emitting the initial state before returning.
  public func startInstall(
    onProgress: (@Sendable (NjunisInstallProgress) async -> Void)? = nil
  ) async -> NjunisInstallProgress {
    let observerID: UUID? = onProgress.map { handler in
      let id = UUID()
      observers[id] = handler
      return id
    }
    if let latest, latest.isInProgress {
      await onProgress?(latest)
      return latest
    }
    let support = dependencies.platformSupport()
    let appInstalled = dependencies.findInstalledApp() != nil
    let integrationEnabled = await dependencies.isIntegrationEnabled()
    if !support.supported, !appInstalled {
      let unsupported = NjunisInstallProgress(
        phase: .unsupported,
        appInstalled: false,
        daemonReachable: false,
        claudeHooksInstalled: false,
        integrationEnabled: integrationEnabled,
        version: nil,
        message: support.reason ?? "Njunis requires macOS on Apple silicon.",
        updatedAt: dependencies.now()
      )
      latest = unsupported
      if let observerID {
        observers.removeValue(forKey: observerID)
      }
      await onProgress?(unsupported)
      return unsupported
    }
    let initial = NjunisInstallProgress(
      phase: .checking,
      appInstalled: appInstalled,
      daemonReachable: false,
      claudeHooksInstalled: false,
      integrationEnabled: integrationEnabled,
      version: latest?.version,
      message: appInstalled ? "Checking Njunis on this Mac…" : "Checking latest Njunis release…",
      updatedAt: dependencies.now()
    )
    latest = initial
    await onProgress?(initial)
    activeTask?.cancel()
    activeTask = Task { [weak self] in
      await self?.runFlow()
    }
    return initial
  }

  /// Waits for the currently active install task to finish (used by CLI `--json` runner and tests).
  public func waitForCompletion() async {
    await activeTask?.value
  }

  /// Opens `njunis://setup-capture` directly when Njunis is already present (explicit user action).
  public func openSetup() async -> NjunisInstallProgress {
    let appInstalled = dependencies.findInstalledApp() != nil
    let healthz = await dependencies.probeHealthz()
    let integrationEnabled = await dependencies.isIntegrationEnabled()
    guard appInstalled || healthz != nil else {
      return NjunisInstallProgress(
        phase: .failed, appInstalled: false, daemonReachable: false, claudeHooksInstalled: false,
        integrationEnabled: integrationEnabled, version: nil, message: "Njunis is not installed on this Mac yet.",
        updatedAt: dependencies.now()
      )
    }
    do {
      try await dependencies.openSetupCapture()
      let waiting = NjunisInstallProgress(
        phase: .awaitingSetup, appInstalled: true, daemonReachable: healthz != nil,
        claudeHooksInstalled: healthz?.isClaudeCaptureInstalled ?? false,
        integrationEnabled: integrationEnabled, version: healthz?.version,
        message: "Confirm capture setup in the Njunis window on your Mac.",
        updatedAt: dependencies.now()
      )
      await publish(waiting)
      return waiting
    } catch {
      let failed = NjunisInstallProgress(
        phase: .failed, appInstalled: appInstalled, daemonReachable: healthz != nil,
        claudeHooksInstalled: healthz?.isClaudeCaptureInstalled ?? false,
        integrationEnabled: integrationEnabled, version: healthz?.version,
        message: NjunisInstallError.openSetupFailed.userMessage,
        updatedAt: dependencies.now()
      )
      await publish(failed)
      return failed
    }
  }
}
