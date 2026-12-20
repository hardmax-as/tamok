import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// GitHub lookups (PR badges and Changes details) run only after the user turned them on, and stop when the user
/// turns them off. A counting gh stands in for GitHub; nothing leaves the machine.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct GitHubLookupsTests {
  static let reply = #"{"number":9,"title":"t","state":"OPEN","isDraft":false,"url":"https://github.com/e/a/pull/9"}"#

  static func countingGh() -> FakeCommandRunner {
    FakeCommandRunner { request in request.executable == "/fake/gh" ? .ok(reply) : nil }
  }

  static func ghCalls(_ runner: FakeCommandRunner) -> Int {
    runner.requests.count { $0.executable == "/fake/gh" }
  }

  @Test func inboxDiscoveryAndRefreshAskGitHubOnlyWhileLookupsAreOn() async throws {
    let gh = Self.countingGh()
    let lookups = GitHubLookups(allowed: false)
    let provider = PullRequestProvider(runner: gh, lookups: lookups, ghPath: "/fake/gh", ttl: 0)
    let source = FixtureSource(id: "fixture")
    await source.add(SessionSummary(
      id: "work", title: "Work", agent: "claude", source: "fixture", cwd: "/tmp/work", state: .idle,
      statusSource: .stateFile, updatedAt: Date(), branch: "feat/login"
    ))
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.use(pullRequests: provider)
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }

    for _ in 0 ..< 5 {
      await registry.refreshAll()
    }
    await provider.waitForRefreshes()
    #expect(Self.ghCalls(gh) == 0, "no lookup before consent")
    #expect(await registry.session("fixture:work")?.inboxRow?.pullRequest == nil)

    await lookups.set(true)
    for _ in 0 ..< 100 where await registry.session("fixture:work")?.inboxRow?.pullRequest == nil {
      await provider.waitForRefreshes()
      await registry.refreshAll()
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await registry.session("fixture:work")?.inboxRow?.pullRequest?.number == 9)
    #expect(Self.ghCalls(gh) > 0)

    await lookups.set(false)
    await provider.waitForRefreshes()
    #expect(await registry.session("fixture:work")?.inboxRow?.pullRequest == nil, "a shown badge goes at once")
    let afterOff = Self.ghCalls(gh)
    for _ in 0 ..< 5 {
      await registry.refreshAll()
    }
    await provider.waitForRefreshes()
    #expect(Self.ghCalls(gh) == afterOff, "no lookup after consent is withdrawn")
  }

  @Test func openingChangesAsksGitHubOnlyWhileLookupsAreOn() async throws {
    let repo = try await ThrowawayRepo.make()
    defer { repo.delete() }
    try await repo.git(["switch", "-q", "feat/x"])
    let gh = Self.countingGh()
    let lookups = GitHubLookups(allowed: false)
    let service = ChangesService(
      pullRequests: PullRequestDetailCache(runner: gh, lookups: lookups, ghPath: "/fake/gh", ttl: 0)
    )

    #expect(try await service.changes(for: repo.session()).pullRequest == nil)
    #expect(Self.ghCalls(gh) == 0, "no lookup before consent")

    await lookups.set(true)
    #expect(try await service.changes(for: repo.session()).pullRequest?.number == 9)
    let afterOn = Self.ghCalls(gh)
    #expect(afterOn > 0)

    await lookups.set(false)
    #expect(try await service.changes(for: repo.session()).pullRequest == nil)
    #expect(Self.ghCalls(gh) == afterOn, "no lookup after consent is withdrawn")
  }

  @Test func theSettingIsOffAndUndecidedUntilTheUserAnswersThenAppliesAtOnce() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    #expect(config.githubLookups == nil)
    let lookups = GitHubLookups(allowed: config.githubLookups == true)
    #expect(!lookups.isAllowed)
    let service = HostSettingsService(
      config: config,
      environment: .init(home: directory, executablePath: "/x/tamok-host", githubCLI: true, githubLookups: lookups),
      registry: SessionRegistry(broker: PermissionBroker(timeout: .seconds(1))),
      devices: DeviceStore(directory: directory, previewKeys: FixturePreviewKeys()),
      hostStatus: HostStatusSource(hostName: "Mac", power: { nil })
    )
    let first = await service.snapshot(deviceId: "x")
    #expect(first.githubLookups == false && first.githubLookupsUndecided == true)

    try await service.update([SettingChange(key: HostSettingKey.githubLookups, value: .bool(true))])
    #expect(lookups.isAllowed, "on without a restart")
    let on = await service.snapshot(deviceId: "x")
    #expect(on.githubLookups == true && on.githubLookupsUndecided == false && on.restartPending.isEmpty)
    #expect(try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path]).githubLookups == true)

    try await service.update([SettingChange(key: HostSettingKey.githubLookups, value: .bool(false))])
    #expect(!lookups.isAllowed, "off without a restart")
    let off = await service.snapshot(deviceId: "x")
    #expect(off.githubLookups == false && off.githubLookupsUndecided == false)
  }

  @Test func withoutGhThePhoneIsNotAsked() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    let service = HostSettingsService(
      config: config,
      environment: .init(
        home: directory, executablePath: "/x/tamok-host", githubCLI: false, githubLookups: GitHubLookups(allowed: false)
      ),
      registry: SessionRegistry(broker: PermissionBroker(timeout: .seconds(1))),
      devices: DeviceStore(directory: directory, previewKeys: FixturePreviewKeys()),
      hostStatus: HostStatusSource(hostName: "Mac", power: { nil })
    )
    let snapshot = await service.snapshot(deviceId: "x")
    #expect(snapshot.githubLookups == false && snapshot.githubLookupsUndecided == false)
  }
}
