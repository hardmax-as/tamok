import Foundation
import Synchronization
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LocalUsageAndCLITests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "tamok-usage-cli-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func claudeFixture(percent: Double, reset: Date, expiredReset: Date? = nil) -> Data {
    let iso = ISO8601DateFormatter()
    let fetchedMs = Int64(Self.now.addingTimeInterval(-60).timeIntervalSince1970 * 1000)
    var entries = [
      """
      {"kind":"session_all","group":"session","percent":\(percent),"resets_at":"\(iso.string(from: reset))"}
      """,
      """
      {"kind":"weekly_model","group":"weekly","scope":{"model":{"display_name":"Sonnet"}},"percent":82.0,\
      "resets_at":"\(iso.string(from: reset))"}
      """,
    ]
    if let expiredReset {
      entries.append(
        """
        {"kind":"expired_window","group":"session","percent":99.0,"resets_at":"\(iso.string(from: expiredReset))"}
        """
      )
    }
    let json = """
    {"cachedUsageUtilization":{"fetchedAtMs":\(fetchedMs),"utilization":{"limits":[\(entries.joined(separator: ","))]}}}
    """
    return Data(json.utf8)
  }

  private func geminiFixture(reset: Date) -> Data {
    let iso = ISO8601DateFormatter()
    let resetString = iso.string(from: reset)
    let json = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [{
            "name": "Gemini Models",
            "buckets": [
              {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.62, "reset_time": "\(resetString)"},
              {"id": "gemini-5h", "window": "5h", "remaining_fraction": 0.75, "reset_time": "\(resetString)"}
            ]
          }]
        }
      }
    }
    """
    return Data(json.utf8)
  }

  @Test func parsesClaudeCodexAndGeminiUsageWindowsSafely() {
    let now = Self.now
    let futureReset = now.addingTimeInterval(3600)
    let pastReset = now.addingTimeInterval(-600)
    let iso = ISO8601DateFormatter()

    let claudeWindows = LocalUsageMetricsReader.parseClaudeWindows(
      claudeFixture(percent: 24.5, reset: futureReset, expiredReset: pastReset),
      now: now
    )
    #expect(claudeWindows.count == 3)
    #expect(claudeWindows[0].percentUsed == 24.5 && claudeWindows[0].windowMinutes == 300)
    #expect(claudeWindows[1].model == "Sonnet" && claudeWindows[1].windowMinutes == 10080)
    #expect(claudeWindows[2].percentUsed == nil)

    let resetEpoch = Int(futureReset.timeIntervalSince1970)
    let timestamp = iso.string(from: now.addingTimeInterval(-30))
    let codexJSON = """
    {"type":"event_msg","timestamp":"\(timestamp)","payload":{"type":"token_count",\
    "rate_limits":{"limit_id":"codex","plan_type":"pro",\
    "primary":{"used_percent":12,"window_minutes":300,"resets_at":\(resetEpoch)},\
    "secondary":{"used_percent":91,"window_minutes":10080,"resets_at":\(resetEpoch)}}}}
    """
    let codexReadings = LocalUsageMetricsReader.parseCodexReadings(Data(codexJSON.utf8))
    let codexWindows = LocalUsageMetricsReader.codexWindows(codexReadings, now: now)
    #expect(codexWindows.count == 2)
    #expect(codexWindows[0].percentUsed == 12 && codexWindows[1].percentUsed == 91)

    let geminiWindows = LocalUsageMetricsReader.parseGeminiWindows(geminiFixture(reset: futureReset), now: now)
    #expect(geminiWindows.count == 2)
    #expect(geminiWindows[0].id == "gemini:5h" && Int((geminiWindows[0].percentUsed ?? -1).rounded()) == 25)
    #expect(geminiWindows[1].id == "gemini:weekly" && Int((geminiWindows[1].percentUsed ?? -1).rounded()) == 38)
  }

  @Test func localUsageStoreThrottlesAndMergesWithPairedHosts() async throws {
    let root = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Self.now
    let futureReset = now.addingTimeInterval(7200)
    let claudeFile = root.appending(path: ".claude.json")
    try claudeFixture(percent: 30, reset: futureReset).write(to: claudeFile)

    let calls = Mutex(0)
    let geminiData = geminiFixture(reset: futureReset)
    let config = LocalUsageMetricsReader.Configuration(
      claudeConfigFile: claudeFile,
      codexDirectory: root.appending(path: ".codex"),
      agyExecutablePath: "/fake/bin/agy",
      homeDirectory: root
    )
    let reader = LocalUsageMetricsReader(
      configuration: config,
      runCommand: { _, _, _ in
        calls.withLock { $0 += 1 }
        return geminiData
      },
      isExecutable: { $0 == "/fake/bin/agy" }
    )
    let store = LocalUsageMetricsStore(reader: reader, minimumAutomaticInterval: 60, geminiInterval: 300)

    await store.refreshIfDue(now: now)
    #expect(calls.withLock { $0 } == 1 && store.limits?.windows.count == 4)

    await store.refreshIfDue(now: now.addingTimeInterval(20))
    #expect(calls.withLock { $0 } == 1)

    await store.refreshIfDue(now: now.addingTimeInterval(70))
    #expect(calls.withLock { $0 } == 1 && store.limits?.windows.count == 4)

    await store.refreshNow(now: now.addingTimeInterval(80))
    #expect(calls.withLock { $0 } == 2)

    let workspace = Workspace(fixtures: Workspace.fixtures)
    let pairedWindow = UsageWindow(
      id: "codex:codex:primary", agent: "codex", windowMinutes: 300,
      percentUsed: 15, resetsAt: futureReset, capturedAt: now
    )
    workspace.hosts.first?.store.apply(.usageLimits(UsageLimits(windows: [pairedWindow], asOf: now)))

    let merged = workspace.usage(at: now, localLimits: store.limits)
    #expect(merged.providers.map(\.provider.name) == ["Claude", "Codex", "Gemini"])
  }

  @Test(arguments: [(74.9, WorkspaceUsage.Level.normal), (75.0, .warning), (89.9, .warning), (90.0, .critical)])
  func statusBarUsageThresholdsHighlightWarningAndCritical(percent: Double, expected: WorkspaceUsage.Level) throws {
    let window = UsageWindow(
      id: "claude:session", agent: "claude", windowMinutes: 300,
      percentUsed: percent, resetsAt: Self.now.addingTimeInterval(5400), capturedAt: Self.now
    )
    let usage = WorkspaceUsage(limits: UsageLimits(windows: [window], asOf: Self.now), now: Self.now)
    let reading = try #require(usage.providers.first)
    #expect(reading.statusBarLevel == expected)
    #expect(reading.resetCountdown(from: Self.now).hasPrefix("Resets in 1h 30m"))
  }

  @Test func cliInspectorParsesVersionsAndMapsUpdateCommands() {
    #expect(CLIUpdateInspector.parseVersion(from: "2.1.332 (Claude Code)\n") == "2.1.332")
    #expect(CLIUpdateInspector.parseVersion(from: "codex-cli v0.169.0\n") == "0.169.0")
    #expect(CLIUpdateInspector.parseVersion(from: "tamok-host 0.1.7 (protocol v1)\n") == "0.1.7")
    #expect(CLIUpdateInspector.parseVersion(from: "zmx 1.0.2-beta.1\n") == "1.0.2-beta.1")
    #expect(CLIUpdateInspector.parseVersion(from: "   \n\t  ") == nil)

    #expect(
      CLIUpdateInspector.updateCommand(for: .claude, installedPath: "/Users/me/.local/bin/claude")
        == "claude update"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .claude, installedPath: "/opt/homebrew/bin/claude")
        == "brew upgrade --cask claude-code"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .claude, installedPath: "/usr/local/Cellar/claude/1.0/bin/claude")
        == "brew upgrade --cask claude-code"
    )
    #expect(
      CLIUpdateInspector.updateCommand(
        for: .claude,
        installedPath: "/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js"
      ) == "npm update -g @anthropic-ai/claude-code"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .claude, installedPath: "/Users/me/.npm-global/bin/claude")
        == "npm update -g @anthropic-ai/claude-code"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .claude, installedPath: nil)
        == "npm install -g @anthropic-ai/claude-code"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .codex, installedPath: "/Users/me/.bun/bin/codex")
        == "npm update -g @openai/codex"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .zmx, installedPath: "/opt/homebrew/bin/zmx")
        == "brew upgrade zmx"
    )
  }

  @Test func cliInspectorMapsPiUpdateCommands() {
    #expect(
      CLIUpdateInspector.updateCommand(for: .pi, installedPath: nil)
        == "npm install -g @earendil-works/pi-coding-agent"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .pi, installedPath: "/opt/homebrew/bin/pi")
        == "brew upgrade pi"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .pi, installedPath: "/Users/me/.bun/bin/pi")
        == "npm update -g @earendil-works/pi-coding-agent"
    )
    #expect(
      CLIUpdateInspector.updateCommand(for: .pi, installedPath: "/Users/me/.local/bin/pi")
        == "pi update pi"
    )
  }

  @Test func cliStoreRunsOnlyOnExplicitInspection() async {
    let invocations = Mutex<[String]>([])
    let inspector = CLIUpdateInspector(
      bundledHostHelper: nil,
      searchDirectories: ["/opt/homebrew/bin", "/fake/local/bin"],
      runVersion: { executable, args, _, _ in
        invocations.withLock { $0.append("\(executable) \(args.joined(separator: " "))") }
        switch URL(fileURLWithPath: executable).lastPathComponent {
        case "claude": return Data("2.1.332 (Claude Code)\n".utf8)
        case "zmx": return Data("zmx 1.0.0\n".utf8)
        default: return nil
        }
      },
      isExecutable: { $0 == "/fake/local/bin/claude" || $0 == "/opt/homebrew/bin/zmx" }
    )

    let store = CLIUpdateStore(inspector: inspector)
    #expect(store.statuses.isEmpty && invocations.withLock { $0 }.isEmpty)

    await store.inspect()
    #expect(store.statuses.count == CLIToolID.allCases.count)
    #expect(store.installedCount == 2 && store.lastCheckedAt != nil)
    #expect(store.statuses.first { $0.tool == .claude }?.version == "2.1.332")
    #expect(store.statuses.first { $0.tool == .zmx }?.version == "1.0.0")
    #expect(store.statuses.first { $0.tool == .codex }?.isInstalled == false)
    #expect(invocations.withLock { $0 } == ["/fake/local/bin/claude --version", "/opt/homebrew/bin/zmx version"])
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct CLIBatchActionTests {
  @Test func cliBatchPlansUpdateInstalledAndInstallMissingSeparately() throws {
    let statuses: [CLIToolStatus] = [
      CLIToolStatus(
        tool: .claude,
        executablePath: "/Users/me/.local/bin/claude",
        version: "2.1.0",
        updateCommand: "claude update"
      ),
      CLIToolStatus(
        tool: .codex,
        executablePath: "/opt/homebrew/bin/codex",
        version: "0.170.0",
        updateCommand: "brew upgrade --cask codex"
      ),
      CLIToolStatus(
        tool: .agy,
        executablePath: nil,
        version: nil,
        updateCommand: CLIUpdateInspector.updateCommand(for: .agy, installedPath: nil)
      ),
      CLIToolStatus(
        tool: .opencode,
        executablePath: nil,
        version: nil,
        updateCommand: CLIUpdateInspector.updateCommand(for: .opencode, installedPath: nil)
      ),
      CLIToolStatus(
        tool: .zmx,
        executablePath: nil,
        version: nil,
        updateCommand: CLIUpdateInspector.updateCommand(for: .zmx, installedPath: nil)
      ),
      CLIToolStatus(
        tool: .rosta,
        executablePath: "/Applications/Tamok.app/tamok-host",
        version: "0.2.2",
        updateCommand: "tamok-host --version"
      ),
    ]

    let updatePlan = try #require(CLIUpdateInspector.batchPlan(for: statuses, action: .updateInstalled))
    #expect(updatePlan.count == 2)
    #expect(updatePlan.tools.map(\.tool) == [.claude, .codex])
    #expect(updatePlan.command.contains("claude update"))
    #expect(updatePlan.command.contains("brew upgrade --cask codex"))
    #expect(!updatePlan.command.contains("tamok-host --version"))

    let installPlan = try #require(CLIUpdateInspector.batchPlan(for: statuses, action: .installMissing))
    #expect(installPlan.count == 2)
    #expect(installPlan.tools.map(\.tool) == [.agy, .opencode])
    #expect(installPlan.command.contains("brew install --cask antigravity"))
    #expect(installPlan.command.contains("brew install opencode"))
    #expect(!installPlan.command.contains("brew install zmx"))
  }

  @Test func statusBarProvidersIncludeResetAndUnknownAlongsideNumericReadings() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let windows: [UsageWindow] = [
      UsageWindow(
        id: "claude:weekly_all", agent: "claude", windowMinutes: 10080,
        percentUsed: nil, resetsAt: now.addingTimeInterval(-3600), capturedAt: now.addingTimeInterval(-7200)
      ),
      UsageWindow(
        id: "codex:codex:primary", agent: "codex", windowMinutes: 300,
        percentUsed: 85, resetsAt: now.addingTimeInterval(3600), capturedAt: now
      ),
      UsageWindow(
        id: "gemini:weekly", agent: "gemini", windowMinutes: 10080,
        percentUsed: 10, resetsAt: now.addingTimeInterval(3600), capturedAt: now
      ),
    ]
    let usage = WorkspaceUsage(limits: UsageLimits(windows: windows, asOf: now), now: now)
    #expect(usage.providers.map(\.provider.name) == ["Codex", "Gemini"])
    #expect(usage.statusBarProviders.map(\.provider.name) == ["Claude", "Codex", "Gemini"])
    #expect(usage.statusBarProviders.first?.observation == .reset)
  }

  @Test func localCommandWaitsForSlowShutdownAfterStdoutEOF() {
    // Mirrors `agy usage --json` closing stdout before background MCP shutdown completes (> 200 ms).
    let output = LocalCommand.read(
      "/bin/sh",
      ["-c", "printf '{\"status\":\"SUCCESS\"}' ; exec >&- ; sleep 0.45"],
      timeout: .seconds(5)
    )
    #expect(output == Data("{\"status\":\"SUCCESS\"}".utf8))
  }
}
