import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Read-only smoke test against this Mac's real zmx/Claude/Codex/herdr state. Skipped unless
/// `TAMOK_REAL_SMOKE=1`. It only reads: lists, plus the plain screen of working agents without a
/// transcript activity line (`zmx history --screen`); no send, nothing written. It prints counts, never
/// titles, paths, screens or transcript text.
@Suite(.timeLimit(.minutes(5)), .enabled(if: ProcessInfo.processInfo.environment["TAMOK_REAL_SMOKE"] == "1"))
struct RealMachineSmokeTests {
  @Test func listsRealSessionsReadOnly() async throws {
    let runner = ProcessCommandRunner()
    let zmx = ZmxSource(
      runner: runner,
      claude: ClaudeCodeEnricher(runner: runner),
      codex: CodexEnricher(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let clock = ContinuousClock()
    var sessions: [SessionSummary] = []
    let cold = try await clock.measure { sessions = try await zmx.discover() }
    let workingBefore = await workingCodexScreens(sessions, runner: runner)
    let warm = try await clock.measure { sessions = try await zmx.discover() }
    let workingAfter = await workingCodexScreens(sessions, runner: runner)
    let busy = workingBefore.intersection(workingAfter)
    let missed = sessions.count { busy.contains($0.id) && $0.state != .working }
    print("Codex screens working across discovery: \(busy.count), missed: \(missed)")
    #expect(missed == 0)
    print("discover: cold \(cold), warm \(warm)")
    let agents = Dictionary(grouping: sessions, by: \.agent).mapValues(\.count)
    let states = Dictionary(grouping: sessions) { "\($0.state)" }.mapValues(\.count)
    print("real zmx sessions: \(sessions.count) by agent \(agents) by state \(states)")
    let codex = sessions.filter { $0.agent == "codex" }
    print("Codex: \(codex.count) total, \(codex.count { $0.state == .working }) working, "
      + "\(codex.count { $0.state == .idle }) idle")
    print("with repoRoot: \(sessions.count { $0.repoRoot != nil }), with transcript: "
      + "\(sessions.count { $0.capabilities.contains(.readTranscript) })")
    #expect(sessions.allSatisfy { $0.id.hasPrefix("zmx:") })
    // TAM-39: how often the transcript mtime (in updatedAt) would have lied about activity.
    let withActivity = sessions.filter { $0.inboxRow?.lastActivityAt != nil }
    let mtimeAhead = withActivity.count { session in
      session.updatedAt.timeIntervalSince(session.inboxRow?.lastActivityAt ?? session.updatedAt) > 600
    }
    print("last activity: \(withActivity.count) of \(sessions.count) sessions, "
      + "\(mtimeAhead) where updatedAt is > 10 min after it, "
      + "\(sessions.count { $0.inboxRow?.activityLine != nil }) with an activity line")

    let herdr = try await HerdrSource().discover()
    print("real herdr panes: \(herdr.count)")
  }

  private func workingCodexScreens(_ sessions: [SessionSummary], runner: ProcessCommandRunner) async -> Set<String> {
    var working = Set<String>()
    for row in sessions where row.agent == "codex" && row.id.hasPrefix("zmx:") {
      let name = String(row.id.dropFirst(4).prefix { $0 != "~" })
      guard ZmxParsers.isAddressable(name) else { continue }
      let command = CommandRequest(
        ZmxSource.Configuration().zmxPath,
        ["history", name, "--screen"],
        timeout: .seconds(2),
        maxOutputBytes: WireLimits.maxScreenBytes
      )
      if let result = try? await runner.run(command), result.status == 0,
         ScreenActivity.codexWorkingLine(result.stdoutString) != nil
      {
        working.insert(row.id)
      }
    }
    return working
  }

  /// TAM-46: which adapters auto-detection registers here, and how many hook-only sessions exist (ids and
  /// counts only).
  @Test func detectsAdaptersAndHookOnlySessionsReadOnly() async throws {
    var active: [String] = []
    var needsSetup: [String: String] = [:]
    for probe in SourceRegistration.probes() {
      switch await probe.check() {
      case .active: active.append(probe.id)
      case let .needsSetup(reason): needsSetup[probe.id] = reason
      case .inactive: break
      }
    }
    print("active adapters: \(active)")
    print("adapters waiting for a setting: \(needsSetup)")
    let runner = ProcessCommandRunner()
    let plain = PlainTerminalSource(
      runner: runner, claude: ClaudeCodeEnricher(runner: runner), codex: CodexEnricher(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let sessions = try await plain.discover()
    let agents = Dictionary(grouping: sessions, by: \.agent).mapValues(\.count)
    print("hook-only sessions: \(sessions.count) by agent \(agents)")
    #expect(sessions.allSatisfy { $0.capabilities.isDisjoint(with: [.sendText, .sendKeys, .readScreen]) })
  }

  /// TAM-22: the repo catalog from this Mac's real session files and SupaCode list, read-only (counts and timing
  /// only, never paths or names).
  @Test func buildsTheRepoCatalogReadOnly() async {
    let reader = RepoCatalogReader(runner: ProcessCommandRunner())
    let clock = ContinuousClock()
    var reading = RepoCatalogReading(catalog: RepoCatalog(repos: [], asOf: Date()))
    let cold = await clock.measure { reading = await reader.read(now: Date()) }
    let warm = await clock.measure { reading = await reader.read(now: Date()) }
    let repos = reading.catalog.repos
    print("repo catalog: cold \(cold), warm \(warm); \(repos.count { $0.kind == .git }) repos, "
      + "\(repos.count { $0.kind == .folder }) folders, "
      + "\(repos.reduce(0) { $0 + ($1.worktrees?.count ?? 0) }) worktrees, "
      + "\(repos.count { $0.logo != nil }) logos, \(repos.count { $0.lastSeenAt == nil }) only from SupaCode")
    #expect(repos.count <= WireLimits.maxRepos)
  }
}
