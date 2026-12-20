import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
final class StartDestinationTests {
  private let domain: String
  private let defaults: UserDefaults
  private var preferences: StartPreferences {
    StartPreferences(defaults: defaults)
  }

  init() throws {
    let domain = "start-tests-" + UUID().uuidString
    self.domain = domain
    defaults = try #require(UserDefaults(suiteName: domain))
  }

  isolated deinit {
    defaults.removePersistentDomain(forName: domain)
  }

  @Test(arguments: [false, true])
  func selectingSecondMachineWithIdenticalRepoPathWritesOnlyThere(resume: Bool) async throws {
    let first = StartDestinationClient("laptop")
    let second = StartDestinationClient("mini")
    let model = try #require(StartSessionModel(destinations: choices(first, second), preferences: preferences))
    #expect(model.destinations.map(\.host.name) == ["MacBook Pro", "Mac mini"])
    await model.load()
    model.conversationId = first.conversation.id
    model.newWorktree = true
    model.branch = "laptop-branch"
    model.selectedHostId = "mini"

    #expect(model.destination.host.name == "Mac mini")
    #expect(model.repo.worktrees?.map(\.path) == ["/dev/shared", "/wt/mini"])
    #expect(model.conversationId.isEmpty && model.options == nil && model.target == nil)
    #expect(!model.newWorktree && model.branch.isEmpty)
    #expect(!model.canStart)
    #expect(await model.start() == false, "old terminal options cannot authorize a new host")
    await model.load()
    #expect(model.options?.conversations == [second.conversation])
    #expect(first.writes.isEmpty && second.writes.isEmpty, "choosing a host only reads")

    model.agent = .codex
    if resume {
      model.conversationId = second.conversation.id
    }
    model.brief = "First prompt\nexactly"
    #expect(await model.start())
    #expect(model.startedKey == HostSessionKey(hostId: "mini", sessionId: "mini-session"))
    #expect(first.writes.isEmpty)
    let request = try #require(second.writes.first)
    #expect(second.writes.count == 1)
    #expect(request.place == StartPlace(repoId: "/dev/shared", path: "/dev/shared"))
    #expect(request.targetId == "mini-terminal")
    #expect(request.brief == model.brief && request.agent == .codex)
    #expect(second.resumedIds == (resume ? [second.conversation.id] : []))
  }

  @Test func onlyExplicitCancellationSendsTheTimedOutClaimToItsHost() async throws {
    let host = StartDestinationClient("laptop")
    let claim = UUID()
    host.blockedClaim = claim
    let model = try #require(StartSessionModel(destinations: choices(host, nil)))
    await model.load()
    model.agent = host.conversation.agent
    model.conversationId = host.conversation.id
    #expect(await model.start() == false)
    #expect(model.timedOutResumeClaim == claim)
    model.timedOutResumeClaim = nil
    #expect(host.cancelledClaims.isEmpty)
    #expect(await model.start() == false)
    let offered = try #require(model.timedOutResumeClaim)
    await model.cancelResumeClaim(offered)
    #expect(host.cancelledClaims == [claim])
    #expect(host.resumedIds == [host.conversation.id, host.conversation.id])
    #expect(host.writes.isEmpty)
  }

  @Test func lateOptionsFromPreviousMachineCannotReplaceSelectedMachinesConversations() async throws {
    let first = StartDestinationClient("laptop")
    let second = StartDestinationClient("mini")
    first.deferRead = true
    let model = try #require(StartSessionModel(destinations: choices(first, second), preferences: preferences))
    let oldRead = Task { await model.load() }
    await first.waitUntilReading()
    model.selectedHostId = "mini"
    await model.load()
    first.finishRead()
    await oldRead.value
    #expect(model.options?.conversations == [second.conversation])
    #expect(model.target?.id == "mini-terminal")
    #expect(model.canStart)

    model.path = "/wt/mini"
    #expect(!model.canStart && model.options == nil, "changing worktree clears the old folder's conversations")
    await model.load()
    #expect(model.options?.path == "/wt/mini")
    #expect(await model.start())
    #expect(first.writes.isEmpty)
    #expect(second.writes.first?.place.path == "/wt/mini")
  }

  @Test func cancellationSettingsAndPlacesAreLocalUntilOneConfirmedStart() async throws {
    let first = StartDestinationClient("laptop")
    let second = StartDestinationClient("mini")
    second.models = ["codex": [StartModelOption(name: "gpt-6-sol", efforts: ["high"])]]
    let destinations = choices(first, second)
    let catalog = ["shared": destinations]
    func sheet() throws -> StartSessionModel {
      try #require(StartSessionModel(catalog: catalog, catalogId: "shared", preferences: preferences))
    }
    let selected = StartSettings(model: "gpt-6-sol", effort: "high")
    let brief = "-Keep punctuation ‘🌲’ and trailing newlines.\n\n"
    try await editAndCancel(sheet(), selected: selected, brief: brief)
    let model = try sheet()
    model.agent = .codex
    #expect(model.settings == StartSettings())
    let pinned = try #require(model.locations.first { model.pins.contains($0.id) })
    model.select(pinned)
    await model.load()
    model.brief = brief
    model.settings = selected
    #expect(model.command.contains("model_reasoning_effort=\"high\""))
    #expect(first.writes.isEmpty && second.writes.isEmpty)
    #expect(await model.start())
    #expect(await model.start() == false)
    #expect(second.writes.count == 1 && second.writes.first?.brief == brief)
    #expect(second.configurations == [selected] && first.writes.isEmpty)
    let later = try sheet()
    #expect(later.recent.first == pinned.id)
    #expect(later.settings == StartSettings())
    later.agent = .codex
    #expect(later.settings == selected)
    await later.load() // The older host offered no configured start.
    #expect(!later.canStart)
    #expect(await later.start() == false)
    later.conversationId = first.conversation.id
    #expect(await later.start())
    #expect(first.resumedIds == [first.conversation.id] && first.configurations.isEmpty)
    #expect(preferences.settings(for: .codex) == selected)
  }

  private func editAndCancel(_ cancelled: StartSessionModel, selected: StartSettings, brief: String) async throws {
    await cancelled.load()
    let matches = cancelled.locations.filter { $0.matches("/WT/mini") }
    #expect(matches.count == 1)
    let tree = try #require(matches.first)
    cancelled.togglePin(tree)
    cancelled.select(tree)
    await cancelled.load()
    cancelled.agent = .codex
    cancelled.settings = selected
    cancelled.brief = brief
    #expect(cancelled.canStart)
  }

  @Test func openCodeFollowsTheSelectedHostAndOnlySendsOnConfirmation() async throws {
    let old = StartDestinationClient("laptop")
    let installed = StartDestinationClient("mini")
    installed.supportsOpenCode = true
    let destinations = choices(old, installed)
    let model = try #require(StartSessionModel(destinations: destinations, preferences: preferences))
    await model.load()
    #expect(!model.offersOpenCode)
    model.agent = .opencode
    #expect(await model.start() == false)

    let tree = try #require(model.locations.first { $0.id.path == "/wt/mini" })
    model.select(tree)
    await model.load()
    #expect(model.offersOpenCode)
    model.agent = .opencode
    model.brief = "--auto 'quoted'\nsecond line\n"
    #expect(model.command == "opencode --prompt=" + model.brief.debugDescription)
    #expect(model.modelOptions.isEmpty && model.effortOptions.isEmpty)
    model.selectedHostId = "laptop"
    #expect(!model.canStart)
    await model.load()
    #expect(!model.offersOpenCode && !model.canStart)
    #expect(await model.start() == false)
    #expect(old.writes.isEmpty && installed.writes.isEmpty)

    model.select(tree)
    await model.load()
    model.agent = .opencode
    #expect(await model.start())
    #expect(await model.start() == false)
    #expect(old.writes.isEmpty && installed.configurations.isEmpty && installed.resumedIds.isEmpty)
    #expect(installed.writes == [StartSessionRequest(
      sourceId: "tmux", targetId: "mini-terminal", place: StartPlace(repoId: "/dev/shared", path: "/wt/mini"),
      agent: .opencode, brief: model.brief
    )])
  }

  @Test func aPermissionModeNeedsTheHostsListAndTravelsInTheConfiguredStart() async throws {
    let older = StartDestinationClient("laptop")
    let model = try #require(StartSessionModel(destinations: choices(older, nil), preferences: preferences))
    await model.load()
    #expect(model.permissionOptions.isEmpty, "an older host lists no modes")
    model.settings = StartSettings(permission: .plan)
    #expect(!model.settingsAvailable && !model.canStart, "a mode the host would ignore is never sent")

    let current = StartDestinationClient("laptop")
    current.permissionModes = ["claude": [.plan, .acceptEdits], "codex": [.readOnly, .workspaceWrite]]
    let next = try #require(StartSessionModel(destinations: choices(current, nil), preferences: preferences))
    await next.load()
    #expect(next.permissionOptions == [.plan, .acceptEdits])
    next.settings = StartSettings(permission: .plan)
    #expect(next.command.hasPrefix("claude --permission-mode plan"))
    #expect(await next.start())
    #expect(current.configurations == [StartSettings(permission: .plan)])
    next.agent = .codex
    #expect(next.permissionOptions == [.readOnly, .workspaceWrite])
  }

  /// Review 16: choosing a model after a permission mode kept the model and dropped the mode.
  @Test func changingTheModelKeepsThePermissionModeUntilStart() async throws {
    let client = StartDestinationClient("laptop")
    client.models = ["claude": [StartModelOption(name: "opus", efforts: ["high"]), StartModelOption(
      name: "sonnet", efforts: []
    )]]
    client.permissionModes = ["claude": [.plan, .acceptEdits]]
    let model = try #require(StartSessionModel(destinations: choices(client, nil), preferences: preferences))
    await model.load()
    model.settings = StartSettings(permission: .plan)
    model.selectModel("opus")
    model.settings.effort = "high"
    #expect(model.settings == StartSettings(model: "opus", effort: "high", permission: .plan))
    model.selectModel("sonnet")
    #expect(model.settings == StartSettings(model: "sonnet", permission: .plan), "sonnet offers no effort here")
    model.selectModel(nil)
    #expect(model.settings == StartSettings(permission: .plan))
    #expect(model.canStart && model.command.hasPrefix("claude --permission-mode plan"))
    #expect(await model.start())
    #expect(client.configurations == [StartSettings(permission: .plan)])
  }

  @Test func forgettingLaunchSettingsReturnsEveryAgentToTheCLIDefaults() {
    preferences.remember(StartSettings(model: "opus", effort: "high"), for: .claude)
    preferences.remember(StartSettings(permission: .readOnly), for: .codex)
    preferences.forgetLaunchSettings()
    #expect(StartAgent.allCases.allSatisfy { preferences.settings(for: $0) == StartSettings() })
  }

  @Test func suggestionsFollowThePlaceAndOnlyFillTheBrief() {
    let repo = RepoEntry(id: "/dev/app", name: "app", kind: .git, worktrees: [
      WorktreeEntry(path: "/dev/app", branch: "main", isMain: true),
      WorktreeEntry(path: "/wt/login", branch: "fix/login", isMain: false),
    ])
    let main = StartSuggestions.make(repo: repo, path: "/dev/app", newWorktree: false, branch: "")
    #expect(main.count == 2 && main[0].hasPrefix("Run the tests"))
    let feature = StartSuggestions.make(repo: repo, path: "/wt/login", newWorktree: false, branch: "")
    #expect(feature.first == "Review the changes on fix/login against the default branch and list what is left.")
    let fresh = StartSuggestions.make(repo: repo, path: "/dev/app", newWorktree: true, branch: " feat/x ")
    #expect(fresh.first?.hasPrefix("Work on feat/x:") == true)
    let folder = RepoEntry(id: "/docs", name: "docs", kind: .folder)
    #expect(StartSuggestions.make(repo: folder, path: "/docs", newWorktree: false, branch: "").count == 1)
  }

  @Test func singleMachineAndSplitRepoNamesKeepTheirOwnDestinations() throws {
    let first = StartDestinationClient("laptop")
    let second = StartDestinationClient("mini")
    let single = choices(first, nil)
    #expect(single.count == 1)
    let model = try #require(StartSessionModel(destinations: single, preferences: preferences))
    #expect(model.destination.host.name == "MacBook Pro")
    #expect(StartSessionModel(destinations: [], preferences: preferences) == nil)
    let split = choices(first, second, secondName: "different", repoId: "mini:/dev/shared")
    #expect(split.map(\.id) == ["mini"])
    #expect(split.first?.repo.id == "/dev/shared", "layout prefixes never reach a host")
  }
}

private extension StartDestinationTests {
  func choices(
    _ first: StartDestinationClient, _ second: StartDestinationClient?,
    secondName: String = "shared", repoId: String = "/dev/shared"
  ) -> [StartDestination] {
    var sources = [source("laptop", "MacBook Pro", "shared")]
    if second != nil {
      sources.append(source("mini", "Mac mini", secondName))
    }
    let merged = InboxMerge.merge(sources)
    let clients: [String: any HostClient] = second.map { ["laptop": first, "mini": $0] } ?? ["laptop": first]
    return StartDestination.choices(repoId: repoId, in: merged) { clients[$0] }
  }

  func source(_ id: String, _ name: String, _ repoName: String) -> HostInboxSource {
    HostInboxSource(
      host: InboxHost(id: id, name: name), sessions: [],
      catalog: RepoCatalog(repos: [RepoEntry(
        id: "/dev/shared", name: repoName, kind: .git, worktrees: [
          WorktreeEntry(path: "/dev/shared", branch: "main", isMain: true),
          WorktreeEntry(path: "/wt/\(id)", branch: id, isMain: false),
        ]
      )], asOf: Date(timeIntervalSince1970: 0))
    )
  }
}

final class StartDestinationClient: HostClient {
  let id: String
  var writes: [StartSessionRequest] = []
  var resumedIds: [String] = []
  var blockedClaim: UUID?
  var cancelledClaims: [UUID] = []
  var models: [String: [StartModelOption]]?
  var supportsOpenCode: Bool?
  var supportsPi: Bool?
  var permissionModes: [String: [StartPermission]]?
  var configurations: [StartSettings] = []
  var deferRead = false
  private var pendingRead: CheckedContinuation<StartOptions, Never>?
  private var readStarted: CheckedContinuation<Void, Never>?
  private var pendingOptions: StartOptions?

  init(_ id: String) {
    self.id = id
  }

  var conversation: RecentConversation {
    RecentConversation(id: id + "-conversation", agent: .codex, title: id, updatedAt: Date(timeIntervalSince1970: 0))
  }

  func readStartOptions(repoId: String, path: String) async throws(ConnectionError) -> StartOptions {
    var options = StartOptions(
      requestId: id, repoId: repoId, path: path,
      targets: [StartTarget(id: id + "-terminal", sourceId: "tmux", title: id)], conversations: [conversation],
      launchModels: models, supportsOpenCode: supportsOpenCode, supportsPi: supportsPi
    )
    options.permissionModes = permissionModes
    guard deferRead else { return options }
    pendingOptions = options
    return await withCheckedContinuation {
      pendingRead = $0
      readStarted?.resume()
      readStarted = nil
    }
  }

  func waitUntilReading() async {
    if pendingRead != nil {
      return
    }
    await withCheckedContinuation { readStarted = $0 }
  }

  func finishRead() {
    if let pendingOptions {
      pendingRead?.resume(returning: pendingOptions)
    }
    pendingRead = nil
    pendingOptions = nil
  }

  func startSession(_ request: StartSessionRequest) async throws(ConnectionError) -> StartSessionResult {
    writes.append(request)
    return StartSessionResult(requestId: id, sessionId: id + "-session", cwd: request.place.path)
  }

  func startSession(_ request: StartSessionRequest, settings: StartSettings) async throws(ConnectionError)
    -> StartSessionResult
  {
    configurations.append(settings)
    return try await startSession(request)
  }

  func resumeSession(_ request: ResumeSessionRequest) async throws(ConnectionError) -> StartSessionResult {
    resumedIds.append(request.conversationId)
    if let blockedClaim {
      var error = WireError(code: .refused, message: "Already resuming this conversation.")
      error.resumeClaimToCancel = blockedClaim
      throw .server(error)
    }
    return try await startSession(request.start)
  }

  func cancelResumeClaim(_ id: UUID) async throws(ConnectionError) {
    cancelledClaims.append(id)
  }

  func subscribe(sessionId _: String) async {}
  func unsubscribe(sessionId _: String) async {}
  func sendText(_: String, sessionId _: String) async throws(ConnectionError) {}
  func sendKey(_: TerminalKey, sessionId _: String) async throws(ConnectionError) {}
  func answer(permissionId _: String, decision _: PermissionDecision, sessionId _: String)
    async throws(ConnectionError) {}
  func refresh() async {}
  func reconnect() async {}
}
