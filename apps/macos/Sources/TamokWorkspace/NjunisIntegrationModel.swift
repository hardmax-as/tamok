import Foundation
import Observation
import TamokProtocol

/// Controls local Njunis detection, verified one-tap installation, and onboarding dismissal in Tamok Workspace
/// (TAM-152). Delegates all download, signature/notarization verification, and `/healthz` polling to `tamok-host`.
@Observable
final class NjunisIntegrationModel {
  static let onboardingDismissedKey = "workspace.onboarding.njunisDismissed"

  struct Actions: Sendable {
    var readStatus: @Sendable () async -> NjunisInstallProgress?
    var runInstall: @Sendable (@escaping @Sendable (NjunisInstallProgress) async -> Void) async
      -> NjunisInstallProgress?
    var openSetup: @Sendable () async -> NjunisInstallProgress?
    var setEnabled: @Sendable (Bool) async -> Bool
  }

  private let defaults: UserDefaults?
  private let actions: Actions
  private var activeTask: Task<Void, Never>?

  private(set) var progress: NjunisInstallProgress?
  private(set) var isLoading = false
  private(set) var isSavingToggle = false
  private(set) var errorMessage: String?
  private(set) var hostBinaryAvailable: Bool
  private(set) var onboardingDismissed: Bool

  init(
    defaults: UserDefaults? = .standard,
    hostBinaryAvailable: Bool = true,
    actions: Actions
  ) {
    self.defaults = defaults
    self.hostBinaryAvailable = hostBinaryAvailable
    self.actions = actions
    onboardingDismissed = defaults?.bool(forKey: Self.onboardingDismissedKey) ?? false
  }

  convenience init(
    defaults: UserDefaults? = .standard,
    helper: URL? = NjunisIntegrationModel.resolveHostBinary(),
    dataDirectory: URL? = BundledHostInstallation.current?.dataDirectory
  ) {
    let available = helper != nil
    let actions = Actions(
      readStatus: {
        guard let helper else { return nil }
        return await Self.runSingleJSON(
          helper: helper, dataDirectory: dataDirectory, arguments: ["integrations", "njunis", "status", "--json"]
        )
      },
      runInstall: { onLine in
        guard let helper else { return nil }
        return await Self.streamInstallJSON(
          helper: helper, dataDirectory: dataDirectory, onProgress: onLine
        )
      },
      openSetup: {
        guard let helper else { return nil }
        return await Self.runSingleJSON(
          helper: helper, dataDirectory: dataDirectory, arguments: ["integrations", "njunis", "open-setup", "--json"]
        )
      },
      setEnabled: { enabled in
        guard let helper else { return false }
        let action = enabled ? "enable" : "disable"
        return await Self.runStatusOnly(
          helper: helper, dataDirectory: dataDirectory, arguments: ["integrations", "njunis", action]
        )
      }
    )
    self.init(defaults: defaults, hostBinaryAvailable: available, actions: actions)
  }

  var shouldOfferInOnboarding: Bool {
    guard hostBinaryAvailable, !onboardingDismissed else { return false }
    if let progress, progress.phase == .connected || progress.phase == .unsupported {
      return false
    }
    return true
  }

  var isBusy: Bool {
    progress?.isInProgress == true || isSavingToggle
  }

  func dismissOnboarding() {
    onboardingDismissed = true
    defaults?.set(true, forKey: Self.onboardingDismissedKey)
  }

  func refresh() async {
    guard hostBinaryAvailable, !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    if let status = await actions.readStatus() {
      progress = status
      errorMessage = nil
    }
  }

  func startInstall() {
    guard hostBinaryAvailable else {
      errorMessage = "Tamok host helper is not installed on this Mac."
      return
    }
    guard progress?.isInProgress != true else { return }
    errorMessage = nil
    activeTask?.cancel()
    activeTask = Task { [weak self] in
      guard let self else { return }
      let final = await actions.runInstall { [weak self] update in
        await MainActor.run {
          self?.progress = update
        }
      }
      if let final {
        progress = final
      } else if progress == nil || progress?.isInProgress == true {
        errorMessage = "Could not run the Njunis installer helper."
      }
      activeTask = nil
    }
  }

  func openSetup() async {
    guard hostBinaryAvailable else { return }
    errorMessage = nil
    if let updated = await actions.openSetup() {
      progress = updated
    } else {
      errorMessage = "Could not open Njunis capture setup."
    }
  }

  func setEnabled(_ enabled: Bool) async {
    guard hostBinaryAvailable, !isSavingToggle else { return }
    isSavingToggle = true
    defer { isSavingToggle = false }
    errorMessage = nil
    let ok = await actions.setEnabled(enabled)
    if ok {
      await refresh()
    } else {
      errorMessage = "Could not update Njunis integration setting."
    }
  }

  func cancel() {
    activeTask?.cancel()
    activeTask = nil
  }

  nonisolated static func decodeProgressLine(_ line: String) -> NjunisInstallProgress? {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
    return try? WireCoding.decoder().decode(NjunisInstallProgress.self, from: data)
  }

  static func resolveHostBinary(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    bundled: URL? = BundledHostInstallation.current?.helper
  ) -> URL? {
    let fm = FileManager.default
    var candidates: [URL] = []
    if let bundled {
      candidates.append(bundled)
    }
    candidates.append(home.appending(path: ".local/bin/tamok-host"))
    candidates.append(URL(filePath: "/opt/homebrew/bin/tamok-host"))
    candidates.append(URL(filePath: "/usr/local/bin/tamok-host"))
    return candidates.first { fm.isExecutableFile(atPath: $0.path) }
  }

  // MARK: - Subprocess helpers

  @concurrent
  private static func runSingleJSON(
    helper: URL,
    dataDirectory: URL?,
    arguments: [String]
  ) async -> NjunisInstallProgress? {
    guard let data = runProcessOutput(helper: helper, dataDirectory: dataDirectory, arguments: arguments),
          let text = String(data: data, encoding: .utf8)
    else { return nil }
    let lines = text.split(whereSeparator: \.isNewline).reversed()
    for line in lines {
      if let decoded = decodeProgressLine(String(line)) {
        return decoded
      }
    }
    return nil
  }

  @concurrent
  private static func runStatusOnly(helper: URL, dataDirectory: URL?, arguments: [String]) async -> Bool {
    let process = makeProcess(helper: helper, dataDirectory: dataDirectory, arguments: arguments)
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus == 0
    } catch {
      return false
    }
  }

  @concurrent
  private static func streamInstallJSON(
    helper: URL,
    dataDirectory: URL?,
    onProgress: @escaping @Sendable (NjunisInstallProgress) async -> Void
  ) async -> NjunisInstallProgress? {
    let process = makeProcess(
      helper: helper, dataDirectory: dataDirectory, arguments: ["integrations", "njunis", "install", "--json"]
    )
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      return nil
    }
    var last: NjunisInstallProgress?
    do {
      for try await line in pipe.fileHandleForReading.bytes.lines {
        if Task.isCancelled {
          process.terminate()
          break
        }
        if let progress = decodeProgressLine(line) {
          last = progress
          await onProgress(progress)
        }
      }
    } catch {
      process.terminate()
    }
    process.waitUntilExit()
    return last
  }

  private nonisolated static func runProcessOutput(
    helper: URL,
    dataDirectory: URL?,
    arguments: [String]
  ) -> Data? {
    let process = makeProcess(helper: helper, dataDirectory: dataDirectory, arguments: arguments)
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return data
    } catch {
      return nil
    }
  }

  private nonisolated static func makeProcess(
    helper: URL,
    dataDirectory: URL?,
    arguments: [String]
  ) -> Process {
    let process = Process()
    process.executableURL = helper
    process.arguments = arguments
    if let dataDirectory {
      var env = ProcessInfo.processInfo.environment
      env["TAMOK_DATA_DIR"] = dataDirectory.path
      process.environment = env
    }
    return process
  }
}
