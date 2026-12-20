import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// The host's `githubLookups` decides for this Mac (TAM-157): off, undecided (the Workspace asks once) and on.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct PullRequestOptInTests {
  // MARK: - The host's switch: off, undecided, on

  @Test func lookupsRunOnlyWhileTheHostOnThisMacSaysOn() async throws {
    let fake = FakeLookup()
    fake.answers["/dev/app"] = Array(repeating: ["feat/x": PullRequestBadge(number: 3, state: .open)], count: 3)
    let server = SettingsServer(lookups: false, undecided: false)
    let workspace = try await workspace(server, lookup: fake, endpoint: "http://127.0.0.1:47800")
    let host = try #require(workspace.hosts.first)
    let row = WorktreeRow(path: "/dev/app-x", branch: "feat/x", isDefault: false, title: "x")

    // Off: no lookup, no badge.
    host.store.apply(.settings(server.settings))
    #expect(workspace.pullRequestOptIn == .off)
    await workspace.refreshPullRequests(repositories: ["/dev/app"])
    #expect(fake.calls.isEmpty)
    #expect(workspace.pullRequest(for: row, repository: "/dev/app") == nil)
    #expect(workspace.pullRequestQuestionHost == nil)

    // Undecided: still nothing is sent, and the Workspace offers the question.
    server.lookups = nil
    server.undecided = true
    host.store.apply(.settings(server.settings))
    #expect(workspace.pullRequestOptIn == .undecided)
    await workspace.refreshPullRequests(repositories: ["/dev/app"])
    #expect(fake.calls.isEmpty)
    #expect(workspace.pullRequestQuestionHost === host)

    // On: one lookup, and the row shows it.
    server.lookups = true
    server.undecided = false
    host.store.apply(.settings(server.settings))
    #expect(workspace.pullRequestOptIn == .on)
    await workspace.refreshPullRequests(repositories: ["/dev/app"])
    #expect(fake.calls == ["/dev/app"])
    #expect(workspace.pullRequest(for: row, repository: "/dev/app")?.number == 3)

    // Turned off again on the phone: the badges go at once.
    server.lookups = false
    host.store.apply(.settings(server.settings))
    await workspace.refreshPullRequests(repositories: ["/dev/app"])
    #expect(workspace.pullRequest(for: row, repository: "/dev/app") == nil)
    #expect(workspace.pullRequests.badges.isEmpty)
    await host.setConnected(false)
  }

  @Test(arguments: [true, false])
  func answeringSavesTheChoiceThroughTheHostOnce(allow: Bool) async throws {
    let fake = FakeLookup()
    fake.answers["/dev/app"] = [[:]]
    let server = SettingsServer(lookups: nil, undecided: true)
    let workspace = try await workspace(server, lookup: fake, endpoint: "http://127.0.0.1:47800")
    let host = try #require(workspace.hosts.first)
    try await host.connection?.readSettings()
    let asked = try #require(workspace.pullRequestQuestionHost)
    await workspace.answerPullRequestQuestion(asked, allow: allow)
    #expect(server.changes == [SettingChange(key: HostSettingKey.githubLookups, value: .bool(allow))])
    #expect(workspace.pullRequestOptIn == (allow ? .on : .off))
    #expect(workspace.pullRequestQuestionHost == nil)
    await host.setConnected(false)
  }

  @Test func aSaveThatFailsDoesNotAskAgainInTheSameLaunch() async throws {
    let server = SettingsServer(lookups: nil, undecided: true)
    server.refuseWrites = true
    let workspace = try await workspace(server, lookup: FakeLookup(), endpoint: "http://127.0.0.1:47800")
    let host = try #require(workspace.hosts.first)
    try await host.connection?.readSettings()
    let asked = try #require(workspace.pullRequestQuestionHost)
    await workspace.answerPullRequestQuestion(asked, allow: true)
    #expect(workspace.pullRequestOptIn == .undecided)
    #expect(workspace.pullRequestQuestionHost == nil)
    await host.setConnected(false)
  }

  @Test func aRemoteMacDoesNotDecideForThisMac() async throws {
    let fake = FakeLookup()
    let server = SettingsServer(lookups: true, undecided: false)
    let workspace = try await workspace(server, lookup: fake, endpoint: "https://ridge.example.ts.net")
    let host = try #require(workspace.hosts.first)
    host.store.apply(.settings(server.settings))
    #expect(workspace.localHosts.isEmpty)
    #expect(workspace.pullRequestOptIn == .off)
    await workspace.refreshPullRequests(repositories: ["/dev/app"])
    #expect(fake.calls.isEmpty)
    await host.setConnected(false)
  }

  @Test func theHostsSavedChoiceCountsWithoutAPairedHost() {
    let workspace = Workspace(pullRequests: WorktreePullRequests(lookup: FakeLookup()))
    #expect(workspace.pullRequestOptIn == .off)
    workspace.savedGitHubLookups = true
    #expect(workspace.pullRequestOptIn == .on)
    // Undecided in the file: nobody to ask, so nothing runs.
    workspace.savedGitHubLookups = nil
    #expect(workspace.pullRequestOptIn == .off)
    #expect(workspace.pullRequestQuestionHost == nil)
  }

  @Test func savedChoiceIsReadFromConfigJSONOnly() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "tam157-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(await LocalHostConfig.githubLookups(directory: directory) == nil)
    try Data(#"{"port": 47800}"#.utf8).write(to: directory.appending(path: "config.json"))
    #expect(await LocalHostConfig.githubLookups(directory: directory) == nil)
    try Data(#"{"port": 47800, "githubLookups": true}"#.utf8).write(to: directory.appending(path: "config.json"))
    #expect(await LocalHostConfig.githubLookups(directory: directory) == true)
    try Data(#"{"githubLookups": false}"#.utf8).write(to: directory.appending(path: "config.json"))
    #expect(await LocalHostConfig.githubLookups(directory: directory) == false)
  }

  @Test func directLocalGitHubLookupsOptInPersistsAndOverridesSavedConfig() async throws {
    let domain = "local.tamok.github-optin." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let fake = FakeLookup()
    fake.answers["/dev/app"] = [
      ["feat/direct": PullRequestBadge(number: 77, state: .open, checks: .passing)],
    ]
    let workspace = Workspace(defaults: defaults, pullRequests: WorktreePullRequests(lookup: fake))

    // Privacy default: OFF until the user explicitly turns it on.
    #expect(workspace.pullRequestOptIn == .off)
    await workspace.refreshPullRequests(repositories: ["/dev/app"])
    #expect(fake.calls.isEmpty)

    // Direct local toggle works without any paired local host.
    await workspace.setLocalGitHubLookups(true)
    #expect(workspace.pullRequestOptIn == .on)
    #expect(defaults.bool(forKey: Workspace.localGitHubLookupsKey))
    await workspace.refreshPullRequests(repositories: ["/dev/app"], activation: true)
    #expect(fake.calls == ["/dev/app"])
    #expect(workspace.pullRequests.badge(repository: "/dev/app", branch: "feat/direct")?.number == 77)

    // Persists across relaunch with the same defaults suite.
    let reloaded = Workspace(defaults: defaults, pullRequests: WorktreePullRequests(lookup: FakeLookup()))
    #expect(reloaded.pullRequestOptIn == .on)

    // Explicitly turning off clears cached PRs and overrides `savedGitHubLookups == true`.
    workspace.savedGitHubLookups = true
    await workspace.setLocalGitHubLookups(false)
    #expect(workspace.pullRequestOptIn == .off)
    #expect(workspace.pullRequests.badges.isEmpty)
  }

  @Test func ghAuthCheckerReportsNotInstalledNotAuthenticatedAndAvailable() async {
    #expect(await GhAuthChecker.check(ghPath: nil, run: { _, _, _, _ in Data() }) == .notInstalled)
    #expect(await GhAuthChecker.check(ghPath: "/opt/homebrew/bin/gh", run: { _, _, _, _ in nil }) == .notAuthenticated)
    #expect(await GhAuthChecker.check(ghPath: "/opt/homebrew/bin/gh", run: { _, _, _, _ in Data() }) == .available)
  }

  // MARK: - Helpers

  private func workspace(
    _ server: SettingsServer, lookup: FakeLookup, endpoint address: String
  ) async throws -> Workspace {
    let endpoint = try HostEndpoint(userInput: address)
    let workspace = Workspace(
      makeTransport: { _, _ in SettingsTransport(server: server) },
      records: OneRecord(endpoint: endpoint),
      pullRequests: WorktreePullRequests(lookup: lookup)
    )
    await workspace.start(restoring: nil)
    let host = try #require(workspace.hosts.first)
    let deadline = ContinuousClock.now.advanced(by: Readiness.deadline)
    while !host.store.connection.isLive, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(host.store.connection.isLive)
    return workspace
  }
}
