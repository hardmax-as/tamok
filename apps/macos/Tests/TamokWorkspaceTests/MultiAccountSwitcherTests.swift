import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct MultiAccountSwitcherTests {
  @Test func storePersistsNamedProfilesSelectionAndBuildsScopedLaunchScripts() throws {
    let suite = "multi-account-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = AgentAccountStore(defaults: defaults)
    #expect(store.selectedProfile(for: .claude) == nil)
    #expect(store.scopedLaunchScript(executablePath: "/usr/local/bin/claude", provider: .claude) == nil)

    // Reject relative or invalid paths.
    #expect(store.add(provider: .claude, name: "Bad", configDirectory: "relative/path") == nil)
    #expect(store.add(provider: .claude, name: "   ", configDirectory: "/tmp/claude-work") == nil)

    let work = try #require(store.add(provider: .claude, name: "Work", configDirectory: "/tmp/claude-work"))
    let codexTeam = try #require(store.add(provider: .codex, name: "Team", configDirectory: "/tmp/codex-team"))
    store.select(work, for: .claude)
    store.select(codexTeam, for: .codex)

    // Reload from same UserDefaults to prove persistence.
    let reloaded = AgentAccountStore(defaults: defaults)
    #expect(reloaded.selectedProfile(for: .claude) == work)
    #expect(reloaded.selectedProfile(for: .codex) == codexTeam)

    let claudeScript = try #require(reloaded.scopedLaunchScript(
      executablePath: "/Users/dev/.local/bin/claude",
      provider: .claude
    ))
    #expect(claudeScript == "exec env CLAUDE_CONFIG_DIR='/tmp/claude-work' '/Users/dev/.local/bin/claude'")

    let codexScript = try #require(reloaded.scopedLaunchScript(
      executablePath: "/opt/homebrew/bin/codex",
      provider: .codex
    ))
    #expect(codexScript == "exec env CODEX_HOME='/tmp/codex-team' '/opt/homebrew/bin/codex'")

    reloaded.remove(id: work.id)
    #expect(reloaded.selectedProfile(for: .claude) == nil)
  }

  @Test func usageReaderReadsDistinctQuotasAcrossMultipleAccountFolders() async throws {
    let temp = FileManager.default.temporaryDirectory
      .appending(path: "tamok-multi-acct-\(UUID().uuidString)", directoryHint: .isDirectory)
    let workClaude = temp.appending(path: "claude-work", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: workClaude, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    let now = Date(timeIntervalSince1970: 1_797_100_000)
    let fetchedMs = Int64(now.timeIntervalSince1970 * 1000)
    let futureISO = ISO8601DateFormatter().string(from: now.addingTimeInterval(3600))

    let defaultClaudeJSON = """
    {"cachedUsageUtilization":{"fetchedAtMs":\(fetchedMs),\
    "utilization":{"five_hour":{"utilization":22,"resets_at":"\(futureISO)"}}}}
    """
    try Data(defaultClaudeJSON.utf8).write(to: temp.appending(path: ".claude.json"))

    let workClaudeJSON = """
    {"cachedUsageUtilization":{"fetchedAtMs":\(fetchedMs),\
    "utilization":{"five_hour":{"utilization":88,"resets_at":"\(futureISO)"}}}}
    """
    try Data(workClaudeJSON.utf8).write(to: workClaude.appending(path: ".claude.json"))

    let profile = AgentAccountProfile(provider: .claude, name: "Work", configDirectory: workClaude.path)
    let quotas = await AgentAccountUsageReader.readAll(profiles: [profile], home: temp, environment: [:], now: now)

    let defaultQuota = try #require(quotas.first { $0.provider == .claude && $0.profile == nil })
    let workQuota = try #require(quotas.first { $0.provider == .claude && $0.profile?.id == profile.id })
    #expect(defaultQuota.peakPercent(at: now) == 22)
    #expect(workQuota.peakPercent(at: now) == 88)
  }
}
