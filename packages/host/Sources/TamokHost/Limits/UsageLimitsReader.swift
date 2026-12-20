import Foundation
import TamokProtocol

/// Reads the usage limit sources from disk, read-only (TAM-45):
/// - Claude Code: `~/.claude.json` (or `$CLAUDE_CONFIG_DIR/.claude.json`), whole file, capped. Never the
///   `statusLine`, never a write.
/// - Codex: the newest rollouts under `~/.codex/sessions/YYYY/MM/DD/` of the last `lookbackDays` days, a
///   capped tail of each until one holds a `token_count` with `rate_limits`.
/// - Gemini: official `agy usage --json` CLI output via `GeminiUsageReader` (bounded, throttled, read-only).
///
/// An agent whose files or CLI do not exist gets no rows at all (it is not installed or not used here).
public struct UsageLimitsReader: Sendable {
  public struct Configuration: Sendable {
    public var claudeConfigFile: URL
    public var codexDirectory: URL
    public var maxClaudeConfigBytes = 16 * 1024 * 1024
    public var rolloutTailBytes = 256 * 1024
    public var maxRollouts = 8
    /// A weekly window plus a day: older rollouts cannot hold a window that is still open.
    public var lookbackDays = 8
    public var calendar: Calendar

    public init(
      claudeConfigFile: URL = Configuration.defaultClaudeConfigFile(),
      codexDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex"),
      calendar: Calendar = EarningsWindows.calendar()
    ) {
      self.claudeConfigFile = claudeConfigFile
      self.codexDirectory = codexDirectory
      self.calendar = calendar
    }

    /// Where Claude Code keeps its global config: `$CLAUDE_CONFIG_DIR/.claude.json` when the user set that
    /// variable (Tamok only reads it, never sets it), else `~/.claude.json`.
    public static func defaultClaudeConfigFile(
      environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
      if let directory = environment["CLAUDE_CONFIG_DIR"], !directory.isEmpty {
        return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath).appending(path: ".claude.json")
      }
      return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude.json")
    }
  }

  public let configuration: Configuration

  public init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
  }

  public func read(now: Date) -> UsageLimits {
    UsageLimits(windows: claudeWindows(now: now) + codexWindows(now: now), asOf: now)
  }

  public func read(
    now: Date,
    gemini: GeminiUsageReader?,
    opencode: OpenCodeUsageReader? = nil
  ) async -> UsageLimits {
    async let geminiWindows: [UsageWindow] = gemini?.read(now: now) ?? []
    async let opencodeWindows: [UsageWindow] = opencode?.read(now: now) ?? []
    let combined = await claudeWindows(now: now) + codexWindows(now: now) + geminiWindows + opencodeWindows
    return UsageLimits(windows: combined, asOf: now)
  }

  func claudeWindows(now: Date) -> [UsageWindow] {
    let path = configuration.claudeConfigFile.path
    guard FileManager.default.fileExists(atPath: path) else { return [] }
    guard let data = BoundedFile.whole(path, maxBytes: configuration.maxClaudeConfigBytes) else {
      return [UsageLimitParsers.claudeUnknown]
    }
    return UsageLimitParsers.claudeWindows(data, now: now)
  }

  func codexWindows(now: Date) -> [UsageWindow] {
    for path in recentRollouts(now: now).prefix(configuration.maxRollouts) {
      guard let tail = BoundedFile.tail(path, maxBytes: configuration.rolloutTailBytes) else { continue }
      let readings = UsageLimitParsers.codexReadings(tail)
      if !readings.isEmpty {
        return UsageLimitParsers.codexWindows(readings, now: now)
      }
    }
    return []
  }

  /// Rollouts in the day folders of the last `lookbackDays` local days, newest first by modification time.
  func recentRollouts(now: Date) -> [String] {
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
        if let stat = BoundedFile.stat(path) {
          found.append((path, stat.modified))
        }
      }
    }
    return found.sorted { $0.modified > $1.modified }.map(\.path)
  }
}
