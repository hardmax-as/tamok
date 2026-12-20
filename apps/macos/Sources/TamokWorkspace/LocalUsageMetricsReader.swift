import Darwin
import Foundation
import Observation
import TamokProtocol

/// Read-only local usage metrics reader for Claude Code, Codex, and Antigravity (`agy`).
///
/// Mirrors the host's read-only usage readers without blocking `@MainActor`, logging secrets, or
/// modifying user configuration files. All file reads and CLI invocations are strictly bounded.
nonisolated struct LocalUsageMetricsReader: Sendable {
  typealias CommandOutput = @Sendable (_ executable: String, _ arguments: [String], _ timeout: Duration) -> Data?
  typealias CodexWindow = LocalUsageMetricsParsers.CodexWindow
  typealias CodexReading = LocalUsageMetricsParsers.CodexReading

  struct Configuration: Sendable {
    var claudeConfigFile: URL
    var codexDirectory: URL
    var agyExecutablePath: String?
    var homeDirectory: URL
    var environment: [String: String]
    var maxClaudeConfigBytes = 16 * 1024 * 1024
    var rolloutTailBytes = 256 * 1024
    var maxRollouts = 8
    var lookbackDays = 8
    var geminiTimeout: Duration = .seconds(25)
    var geminiMaxOutputBytes = 256 * 1024
    var calendar: Calendar

    init(
      claudeConfigFile: URL? = nil,
      codexDirectory: URL? = nil,
      agyExecutablePath: String? = nil,
      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
      environment: [String: String] = ProcessInfo.processInfo.environment,
      calendar: Calendar = Self.defaultCalendar()
    ) {
      self.claudeConfigFile = claudeConfigFile
        ?? Self.defaultClaudeConfigFile(home: homeDirectory, environment: environment)
      self.codexDirectory = codexDirectory
        ?? Self.defaultCodexDirectory(home: homeDirectory, environment: environment)
      self.agyExecutablePath = agyExecutablePath
      self.homeDirectory = homeDirectory
      self.environment = environment
      self.calendar = calendar
    }

    static func defaultClaudeConfigFile(home: URL, environment: [String: String]) -> URL {
      if let directory = environment["CLAUDE_CONFIG_DIR"], !directory.isEmpty {
        return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath).appending(path: ".claude.json")
      }
      return home.appending(path: ".claude.json")
    }

    static func defaultCodexDirectory(home: URL, environment: [String: String]) -> URL {
      if let directory = environment["CODEX_HOME"], !directory.isEmpty {
        return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath)
      }
      return home.appending(path: ".codex")
    }

    static func defaultCalendar() -> Calendar {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = .current
      return calendar
    }
  }

  struct ReadResult: Sendable {
    let limits: UsageLimits
    let loopbackSucceeded: Bool
  }

  let configuration: Configuration
  private let runCommand: CommandOutput
  private let isExecutable: @Sendable (String) -> Bool
  private let fetchPlanUsage: @Sendable (Date) async -> [UsageWindow]?
  private let triggerPlanUsageRefresh: @Sendable (Date) async -> Void

  init(
    configuration: Configuration = Configuration(),
    runCommand: @escaping CommandOutput = LocalUsageMetricsReader.defaultRunCommand,
    isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
    fetchPlanUsage: (@Sendable (Date) async -> [UsageWindow]?)? = nil,
    triggerPlanUsageRefresh: (@Sendable (Date) async -> Void)? = nil
  ) {
    self.configuration = configuration
    self.runCommand = runCommand
    self.isExecutable = isExecutable
    let home = configuration.homeDirectory
    let env = configuration.environment
    self.fetchPlanUsage = fetchPlanUsage ?? { now in
      await LocalPlanUsageReader.fetch(home: home, environment: env, now: now)
    }
    self.triggerPlanUsageRefresh = triggerPlanUsageRefresh ?? { now in
      await LocalPlanUsageReader.triggerRefresh(home: home, environment: env, now: now)
    }
  }

  @concurrent func read(now: Date, includeGemini: Bool) async -> UsageLimits {
    await readDetailed(now: now, includeGemini: includeGemini, triggerLoopbackRefresh: false).limits
  }

  @concurrent func readDetailed(
    now: Date,
    includeGemini: Bool,
    triggerLoopbackRefresh: Bool = false
  ) async -> ReadResult {
    if triggerLoopbackRefresh {
      await triggerPlanUsageRefresh(now)
    }
    let claude = readClaudeWindows(now: now)
    let codex = readCodexWindows(now: now)
    let gemini = includeGemini ? readGeminiWindows(now: now) : []
    let live = await fetchPlanUsage(now)
    let native = claude + codex + gemini
    let merged = live.map { LocalPlanUsageReader.merge(live: $0, into: native, at: now) } ?? native
    return ReadResult(limits: UsageLimits(windows: merged, asOf: now), loopbackSucceeded: live != nil)
  }

  func readClaudeWindows(now: Date) -> [UsageWindow] {
    let path = configuration.claudeConfigFile.path
    guard FileManager.default.fileExists(atPath: path) else { return [] }
    guard let data = Self.readWholeFile(path, maxBytes: configuration.maxClaudeConfigBytes) else {
      return [LocalUsageMetricsParsers.claudeUnknown]
    }
    let parsed = LocalUsageMetricsParsers.parseClaudeWindows(data, now: now)
    return parsed.isEmpty ? [LocalUsageMetricsParsers.claudeUnknown] : parsed
  }

  func readCodexWindows(now: Date) -> [UsageWindow] {
    for path in recentCodexRollouts(now: now).prefix(configuration.maxRollouts) {
      guard let tail = Self.readFileTail(path, maxBytes: configuration.rolloutTailBytes) else { continue }
      let readings = LocalUsageMetricsParsers.parseCodexReadings(tail)
      if !readings.isEmpty {
        return LocalUsageMetricsParsers.codexWindows(readings, now: now)
      }
    }
    return []
  }

  func readGeminiWindows(now: Date) -> [UsageWindow] {
    guard let executable = resolveAgyExecutable(),
          let output = runCommand(executable, ["usage", "--json"], configuration.geminiTimeout),
          output.count <= configuration.geminiMaxOutputBytes
    else { return [] }
    return LocalUsageMetricsParsers.parseGeminiWindows(output, now: now)
  }

  func resolveAgyExecutable() -> String? {
    if let explicit = configuration.agyExecutablePath {
      return isExecutable(explicit) ? explicit : nil
    }
    var candidates = [
      configuration.homeDirectory.appending(path: ".local/bin/agy").path,
      "/opt/homebrew/bin/agy",
      "/usr/local/bin/agy",
    ]
    if let pathEnv = configuration.environment["PATH"] {
      for entry in pathEnv.split(separator: ":") where entry.hasPrefix("/") {
        candidates.append(URL(fileURLWithPath: String(entry)).appending(path: "agy").path)
      }
    }
    var seen = Set<String>()
    for candidate in candidates where seen.insert(candidate).inserted {
      if isExecutable(candidate) {
        return candidate
      }
    }
    return nil
  }

  static func parseClaudeWindows(_ data: Data, now: Date) -> [UsageWindow] {
    LocalUsageMetricsParsers.parseClaudeWindows(data, now: now)
  }

  static func parseCodexReadings(_ data: Data) -> [CodexReading] {
    LocalUsageMetricsParsers.parseCodexReadings(data)
  }

  static func codexWindows(_ readings: [CodexReading], now: Date) -> [UsageWindow] {
    LocalUsageMetricsParsers.codexWindows(readings, now: now)
  }

  static func parseGeminiWindows(_ data: Data, now: Date) -> [UsageWindow] {
    LocalUsageMetricsParsers.parseGeminiWindows(data, now: now)
  }

  // MARK: - Bounded file helpers

  private func recentCodexRollouts(now: Date) -> [String] {
    let root = configuration.codexDirectory.appending(path: "sessions")
    var found: [(path: String, modified: Date)] = []
    for back in 0 ... configuration.lookbackDays {
      guard let day = configuration.calendar.date(byAdding: .day, value: -back, to: now) else { continue }
      let parts = configuration.calendar.dateComponents([.year, .month, .day], from: day)
      guard let year = parts.year, let month = parts.month, let date = parts.day else { continue }
      let folder = root.appending(path: String(format: "%04d/%02d/%02d", year, month, date))
      guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
      for name in names.prefix(2000) where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
        let path = folder.appending(path: name).path
        if let modified = Self.fileModifiedDate(path) {
          found.append((path, modified))
        }
      }
    }
    return found.sorted { $0.modified > $1.modified }.map(\.path)
  }

  private static func fileModifiedDate(_ path: String) -> Date? {
    var info = stat()
    guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    let seconds = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
    return Date(timeIntervalSince1970: seconds)
  }

  private static func readWholeFile(_ path: String, maxBytes: Int) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
    return data
  }

  private static func readFileTail(_ path: String, maxBytes: Int) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
    defer { try? handle.close() }
    guard let end = try? handle.seekToEnd() else { return nil }
    let start = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
    if start > 0 {
      guard (try? handle.seek(toOffset: start)) != nil else { return nil }
    }
    guard var data = try? handle.read(upToCount: maxBytes) else { return nil }
    if start > 0, let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
      data = data.subdata(in: data.index(after: newline) ..< data.endIndex)
    }
    return data
  }

  private static func defaultRunCommand(_ executable: String, _ arguments: [String], _ timeout: Duration) -> Data? {
    LocalCommand.read(
      executable, arguments, timeout: timeout, maxBytes: 256 * 1024, allowPostEOFExitTimeout: true
    )
  }
}

/// Observable store owning cached local usage limits with throttled periodic updates and explicit manual refresh.
///
/// The last known reading of each window outlives the app (`LocalUsageLastKnown`), so a launch shows it (as
/// "Last 42%") while the first probe runs instead of nothing or "Unknown".
@Observable
final class LocalUsageMetricsStore {
  private let reader: LocalUsageMetricsReader
  private let minimumAutomaticInterval: TimeInterval
  private let geminiInterval: TimeInterval
  @ObservationIgnored private let lastKnown: LocalUsageLastKnown?
  private var cachedGeminiWindows: [UsageWindow] = []
  private var lastGeminiFetchAt: Date?

  private(set) var limits: UsageLimits?
  private(set) var lastUpdatedAt: Date?
  private(set) var refreshing = false
  /// True until this launch's first refresh, Gemini probe included, has answered. Until then a window without any
  /// value is still loading rather than unknown.
  private(set) var firstProbePending = true

  init(
    reader: LocalUsageMetricsReader = LocalUsageMetricsReader(),
    minimumAutomaticInterval: TimeInterval = 60,
    geminiInterval: TimeInterval = 300,
    lastKnownDefaults: UserDefaults? = nil
  ) {
    self.reader = reader
    self.minimumAutomaticInterval = minimumAutomaticInterval
    self.geminiInterval = geminiInterval
    lastKnown = lastKnownDefaults.map(LocalUsageLastKnown.init(defaults:))
  }

  func refreshIfDue(now: Date = Date()) async {
    if let lastUpdatedAt, now.timeIntervalSince(lastUpdatedAt) < minimumAutomaticInterval {
      return
    }
    await performRefresh(now: now, forceGemini: false)
  }

  func refreshNow(now: Date = Date()) async {
    await performRefresh(now: now, forceGemini: true)
  }

  private func performRefresh(now: Date, forceGemini: Bool) async {
    guard !refreshing else { return }
    refreshing = true
    defer {
      refreshing = false
      firstProbePending = false
    }
    // Until this launch's first probe answers, show what an earlier launch read.
    if lastUpdatedAt == nil, limits == nil, let restored = lastKnown?.restore(now: now) {
      limits = restored
    }
    let previousWindows = limits?.windows ?? []
    // Emit fast file-based and loopback readings (Claude, Codex, and live loopback Gemini) immediately.
    let fastResult = await reader.readDetailed(now: now, includeGemini: false, triggerLoopbackRefresh: forceGemini)
    guard !Task.isCancelled else { return }
    let fastWindows = Self.preservingPreviousOnFailure(
      previous: previousWindows,
      fresh: fastResult.limits.windows,
      loopbackSucceeded: fastResult.loopbackSucceeded,
      now: now
    )
    let fastHasGemini = fastWindows.contains { $0.agent == "gemini" && $0.observation(at: now).percent != nil }
    let cachedGemini = activeCachedGeminiWindows(at: now)
    publish(
      LocalPlanUsageReader.merge(live: cachedGemini, into: fastWindows, at: now),
      previous: previousWindows,
      now: now
    )

    let fetchGemini = forceGemini
      || (!fastHasGemini && cachedGeminiWindows.isEmpty && lastGeminiFetchAt == nil)
      || lastGeminiFetchAt.map { now.timeIntervalSince($0) >= geminiInterval } ?? true
    guard fetchGemini else { return }
    let geminiWindows = await readGeminiOnly(now: now)
    guard !Task.isCancelled else { return }
    lastGeminiFetchAt = now
    if !geminiWindows.isEmpty {
      cachedGeminiWindows = geminiWindows
    }
    let liveGemini = activeCachedGeminiWindows(at: now)
    publish(
      LocalPlanUsageReader.merge(live: liveGemini, into: fastWindows, at: now),
      previous: previousWindows,
      now: now
    )
  }

  /// Shows a read with its gaps filled from `previous` and saves what is worth showing after a restart.
  private func publish(_ fresh: [UsageWindow], previous: [UsageWindow], now: Date) {
    let windows = LocalUsageLastKnown.filling(fresh, from: previous, at: now)
    limits = windows.isEmpty ? nil : UsageLimits(windows: windows, asOf: now)
    lastUpdatedAt = now
    lastKnown?.save(windows, now: now)
  }

  /// Keeps previously known non-expired provider windows when a loopback `/plan-usage` fetch fails transiently
  /// so a single timeout never wipes Claude or Gemini out of the status bar.
  private static func preservingPreviousOnFailure(
    previous: [UsageWindow],
    fresh: [UsageWindow],
    loopbackSucceeded: Bool,
    now: Date
  ) -> [UsageWindow] {
    guard !loopbackSucceeded, !previous.isEmpty else { return fresh }
    let freshByAgent = Dictionary(grouping: fresh, by: \.agent)
    let previousByAgent = Dictionary(grouping: previous, by: \.agent)
    // A window the fresh read already has is left to `LocalUsageLastKnown.filling`, so it never comes back as a
    // second copy (`<id>#2`) next to the fresh one.
    let freshIDs = Set(fresh.map(\.id))
    var kept: [UsageWindow] = []
    for (agent, priorWindows) in previousByAgent {
      let currentWindows = freshByAgent[agent] ?? []
      let freshHasPercent = currentWindows.contains { $0.observation(at: now).percent != nil }
      let priorHasPercent = priorWindows.contains { $0.observation(at: now).percent != nil }
      if currentWindows.isEmpty || (!freshHasPercent && priorHasPercent) {
        kept.append(contentsOf: priorWindows.filter { !freshIDs.contains($0.id) })
      }
    }
    guard !kept.isEmpty else { return fresh }
    return LocalPlanUsageReader.merge(live: kept, into: fresh, at: now)
  }

  @concurrent private func readGeminiOnly(now: Date) async -> [UsageWindow] {
    reader.readGeminiWindows(now: now)
  }

  private func activeCachedGeminiWindows(at now: Date) -> [UsageWindow] {
    cachedGeminiWindows.map { window in
      guard let resetsAt = window.resetsAt, resetsAt <= now else { return window }
      var expired = window
      expired.percentUsed = nil
      expired.resetsAt = nil
      return expired
    }
  }
}
