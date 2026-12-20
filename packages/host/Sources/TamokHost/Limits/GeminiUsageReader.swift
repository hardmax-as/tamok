import Foundation
import TamokProtocol

/// Reads Gemini plan quotas exclusively via the official `agy usage --json` CLI command
/// (docs/versions/2026-12-08-antigravity-usage-quotas.md).
///
/// Bounded by a command timeout and output cap, throttled to refresh at most once per `refreshInterval`
/// (default 5 minutes), and returns an empty list cleanly whenever `agy` is missing, offline, or errors.
/// Never reads OAuth tokens or calls undocumented endpoints.
public actor GeminiUsageReader {
  public struct Configuration: Sendable {
    public var executablePath: String?
    public var homeDirectory: URL
    public var environment: [String: String]
    public var timeout: Duration
    public var maxOutputBytes: Int
    public var refreshInterval: TimeInterval

    public init(
      executablePath: String? = nil,
      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
      environment: [String: String] = ProcessInfo.processInfo.environment,
      timeout: Duration = .seconds(25),
      maxOutputBytes: Int = 256 * 1024,
      refreshInterval: TimeInterval = 300
    ) {
      self.executablePath = executablePath
      self.homeDirectory = homeDirectory
      self.environment = environment
      self.timeout = timeout
      self.maxOutputBytes = maxOutputBytes
      self.refreshInterval = refreshInterval
    }
  }

  public let configuration: Configuration
  private let runner: any CommandRunner
  private let isExecutable: @Sendable (String) -> Bool
  private var cachedWindows: [UsageWindow] = []
  private var lastAttemptAt: Date?

  public init(
    configuration: Configuration = Configuration(),
    runner: any CommandRunner = ProcessCommandRunner(),
    isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) {
    self.configuration = configuration
    self.runner = runner
    self.isExecutable = isExecutable
  }

  public func read(now: Date) async -> [UsageWindow] {
    if let lastAttemptAt,
       now >= lastAttemptAt,
       now.timeIntervalSince(lastAttemptAt) < configuration.refreshInterval
    {
      return Self.evaluating(cachedWindows, at: now)
    }
    lastAttemptAt = now
    guard let executable = resolveExecutable() else {
      cachedWindows = []
      return []
    }
    let request = CommandRequest(
      executable,
      ["usage", "--json"],
      timeout: configuration.timeout,
      maxOutputBytes: configuration.maxOutputBytes
    )
    guard let result = try? await runner.run(request),
          result.status == 0,
          !result.truncated
    else {
      cachedWindows = []
      return []
    }
    let parsed = UsageLimitParsers.geminiWindows(result.stdout, now: now)
    cachedWindows = parsed
    return parsed
  }

  func resolveExecutable() -> String? {
    if let explicit = configuration.executablePath {
      return isExecutable(explicit) ? explicit : nil
    }
    var candidates = [
      configuration.homeDirectory.appending(path: ".local/bin/agy").path,
      "/opt/homebrew/bin/agy",
      "/usr/local/bin/agy",
    ]
    if let pathEnv = configuration.environment["PATH"] {
      for entry in pathEnv.split(separator: ":") where !entry.isEmpty {
        candidates.append(URL(fileURLWithPath: String(entry)).appending(path: "agy").path)
      }
    }
    var seen = Set<String>()
    for path in candidates where seen.insert(path).inserted {
      if isExecutable(path) {
        return path
      }
    }
    return nil
  }

  private static func evaluating(_ windows: [UsageWindow], at now: Date) -> [UsageWindow] {
    windows.map { window in
      guard let resetsAt = window.resetsAt, resetsAt <= now else { return window }
      var expired = window
      expired.percentUsed = nil
      expired.resetsAt = nil
      return expired
    }
  }
}
