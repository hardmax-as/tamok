import Foundation
import TamokProtocol

/// Usage quota summary for one configured account profile (Default or a named custom profile).
nonisolated struct AgentAccountQuota: Identifiable, Equatable, Sendable {
  let provider: AgentAccountProvider
  let profile: AgentAccountProfile?
  let accountName: String
  let windows: [UsageWindow]

  var id: String {
    "\(provider.rawValue):\(profile?.id.uuidString ?? "default")"
  }

  /// Highest active usage percentage across this account's non-expired windows, if known.
  func peakPercent(at now: Date) -> Double? {
    windows.compactMap { window -> Double? in
      switch window.observation(at: now) {
      case let .current(percent): percent
      case let .lastKnown(percent, _): percent
      case .reset, .unknown: nil
      }
    }.max()
  }
}

/// Read-only, bounded reader that samples usage limits across multiple named account profiles.
nonisolated enum AgentAccountUsageReader {
  @concurrent static func readAll(
    profiles: [AgentAccountProfile],
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    now: Date = Date()
  ) async -> [AgentAccountQuota] {
    var results: [AgentAccountQuota] = []
    for provider in [AgentAccountProvider.claude, .codex] {
      let defaultWindows = readWindows(
        for: provider,
        configDirectory: nil,
        home: home,
        environment: environment,
        now: now
      )
      results.append(AgentAccountQuota(
        provider: provider,
        profile: nil,
        accountName: "Default",
        windows: defaultWindows
      ))
      for profile in profiles where profile.provider == provider {
        let windows = readWindows(
          for: provider,
          configDirectory: profile.configDirectory,
          home: home,
          environment: environment,
          now: now
        )
        results.append(AgentAccountQuota(
          provider: provider,
          profile: profile,
          accountName: profile.name,
          windows: windows
        ))
      }
    }
    return results
  }

  static func readWindows(
    for provider: AgentAccountProvider,
    configDirectory: String?,
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    now: Date = Date()
  ) -> [UsageWindow] {
    var scopedEnv = environment
    if let configDirectory {
      scopedEnv[provider.environmentVariable] = configDirectory
    } else {
      scopedEnv.removeValue(forKey: provider.environmentVariable)
    }
    let config = LocalUsageMetricsReader.Configuration(homeDirectory: home, environment: scopedEnv)
    let reader = LocalUsageMetricsReader(configuration: config)
    switch provider {
    case .claude:
      return reader.readClaudeWindows(now: now)
    case .codex:
      return reader.readCodexWindows(now: now)
    case .gemini:
      return []
    }
  }
}
