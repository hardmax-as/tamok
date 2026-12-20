import Foundation
import Observation
import TamokProtocol

@Observable
public final class StartSessionModel: Identifiable {
  private let catalog: [String: [StartDestination]]
  public private(set) var catalogId: String
  public var destinations: [StartDestination] {
    catalog[catalogId] ?? []
  }

  let preferences: StartPreferences
  public private(set) var pins: [StartLocation.Key]
  public private(set) var recent: [StartLocation.Key]
  private var drafts: [StartAgent: StartSettings] = [:]
  private var didStart = false
  public private(set) var destination: StartDestination
  public var path: String {
    didSet {
      if oldValue != path {
        invalidateOptions()
      }
    }
  }

  public var newWorktree = false
  public var branch = ""
  public var agent = StartAgent.claude {
    didSet {
      if agent != oldValue {
        conversationId = ""
      }
    }
  }

  public var settings: StartSettings {
    get { drafts[agent] ?? StartSettings() }
    set { drafts[agent] = newValue }
  }

  /// The model picker's change: keeps the chosen permission mode, and the effort while the new model offers it.
  public func selectModel(_ name: String?) {
    let levels = modelOptions.first { $0.name == name }?.efforts ?? []
    var next = settings
    next.model = name
    next.effort = settings.effort.flatMap { levels.contains($0) ? $0 : nil }
    settings = next
  }

  public var modelOptions: [StartModelOption] {
    (options?.launchModels?[agent.rawValue] ?? []).filter { ModelChange.models(for: agent.rawValue).contains($0.name) }
  }

  public var effortOptions: [String] {
    let offered = modelOptions.first { $0.name == settings.model }?.efforts ?? []
    return ModelChange.efforts(for: agent.rawValue).filter(offered.contains)
  }

  public var settingsAvailable: Bool {
    guard settings.supported(for: agent, by: modelOptions) else { return false }
    return settings.permission.map { permissionOptions.contains($0) } ?? true
  }

  /// The permission modes this host accepts for the agent; none from an older host, which would ignore one.
  public var permissionOptions: [StartPermission] {
    (options?.permissionModes?[agent.rawValue] ?? []).filter(StartPermission.choices(for: agent).contains)
  }

  public var brief = ""
  public var target: StartTarget?
  public var conversationId = ""
  public private(set) var options: StartOptions?
  public private(set) var loading = false
  public private(set) var starting = false
  public private(set) var startedKey: HostSessionKey?
  public var timedOutResumeClaim: UUID?
  public private(set) var error: String?
  private var loadGeneration = 0

  public convenience init?(destinations: [StartDestination], preferences: StartPreferences = StartPreferences()) {
    guard let id = destinations.first?.repo.id else { return nil }
    self.init(catalog: [id: destinations], catalogId: id, preferences: preferences)
  }

  public init?(
    catalog: [String: [StartDestination]],
    catalogId: String,
    preferences: StartPreferences = StartPreferences()
  ) {
    guard let first = catalog[catalogId]?.first else { return nil }
    self.catalog = catalog
    self.catalogId = catalogId
    self.preferences = preferences
    drafts = Dictionary(uniqueKeysWithValues: StartAgent.allCases.map { ($0, preferences.settings(for: $0)) })
    pins = preferences.places("start.pins")
    recent = preferences.places("start.recent")
    destination = first
    path = first.repo.id
  }

  public var locations: [StartLocation] {
    catalog.sorted { $0.key < $1.key }.flatMap { key, destinations in
      destinations.flatMap { item in
        let repo = item.repo
        let rootBranch = repo.worktrees?.first { $0.path == repo.id }?.branch
        let root = StartLocation(
          id: .init(host: item.id, repo: repo.id, path: repo.id),
          catalogId: key,
          name: repo.name + (rootBranch.map { " · " + $0 } ?? ""),
          hostName: item.host.name
        )
        return [root] + (repo.worktrees ?? []).filter { $0.path != repo.id }.map { tree in
          StartLocation(
            id: .init(host: item.id, repo: repo.id, path: tree.path),
            catalogId: key,
            name: repo.name + " · " + (tree.branch ?? tree.path),
            hostName: item.host.name
          )
        }
      }
    }
  }

  public func select(_ location: StartLocation) {
    guard !starting, let item = catalog[location.catalogId]?.first(where: { $0.id == location.id.host }) else { return }
    if catalogId != location.catalogId || destination.id != item.id || path != location.id.path {
      invalidateOptions()
    }
    catalogId = location.catalogId
    destination = item
    path = location.id.path
    newWorktree = false
    branch = ""
  }

  public func togglePin(_ location: StartLocation) {
    if pins.contains(location.id) {
      pins.removeAll { $0 == location.id }
    } else {
      pins.append(location.id)
    }
    preferences.savePlaces(pins, key: "start.pins")
  }

  public var repo: RepoEntry {
    destination.repo
  }

  public var selectedHostId: String {
    get { destination.id }
    set {
      guard !starting, newValue != destination.id,
            let selected = destinations.first(where: { $0.id == newValue }) else { return }
      invalidateOptions()
      destination = selected
      path = selected.repo.id
      newWorktree = false
      branch = ""
    }
  }

  public var offersOpenCode: Bool {
    options?.supportsOpenCode == true
  }

  public var offersPi: Bool {
    options?.supportsPi == true
  }

  public var canStart: Bool {
    !didStart && !loading && !starting && target != nil
      && (agent != .opencode || offersOpenCode)
      && (agent != .pi || offersPi)
      && (!conversationId.isEmpty || settingsAvailable) && brief.utf8.count <= WireLimits.maxStartBriefBytes
      && (!newWorktree || (!branch.trimmingCharacters(in: .whitespaces).isEmpty && conversationId.isEmpty))
  }

  public var command: String {
    let resume = resumeCommandFragment
    let flags = conversationId.isEmpty ? settings.arguments(for: agent) : []
    let prompt = brief.isEmpty ? [] : agent.briefArguments(brief.debugDescription)
    let invocation = ([agent.rawValue] + flags).joined(separator: " ") + resume
    return ([invocation] + prompt).joined(separator: " ")
  }

  public func load() async {
    loadGeneration += 1
    let generation = loadGeneration
    loading = true
    error = nil
    target = nil
    options = nil
    conversationId = ""
    do {
      let value = try await destination.client.readStartOptions(repoId: repo.id, path: path)
      guard generation == loadGeneration else { return }
      options = value
      target = value.targets.first
      if value.targets.isEmpty {
        error = "No terminal that can start agents is running on this host."
      }
    } catch {
      guard generation == loadGeneration else { return }
      self.error = Self.message(error)
    }
    if generation == loadGeneration {
      loading = false
    }
  }

  public func start() async -> Bool {
    guard canStart, let target else { return false }
    starting = true
    error = nil
    defer { starting = false }
    let request = StartSessionRequest(
      sourceId: target.sourceId, targetId: target.id,
      place: StartPlace(repoId: repo.id, path: path, newBranch: newWorktree ? branch : nil), agent: agent, brief: brief
    )
    let client = destination.client
    let selected = settings
    let machine = destination.id
    do {
      let result: StartSessionResult
      if conversationId.isEmpty {
        if selected == StartSettings() {
          result = try await client.startSession(request)
        } else {
          result = try await client.startSession(request, settings: selected)
        }
        preferences.remember(selected, for: request.agent)
      } else {
        result = try await client.resumeSession(ResumeSessionRequest(start: request, conversationId: conversationId))
      }
      let used = StartLocation.Key(host: machine, repo: request.place.repoId, path: result.cwd ?? request.place.path)
      recent = [used] + Array(preferences.places("start.recent").filter { $0 != used }.prefix(11))
      preferences.savePlaces(recent, key: "start.recent")
      startedKey = result.sessionId.map { HostSessionKey(hostId: machine, sessionId: $0) }
      didStart = true
      return true
    } catch {
      self.error = Self.message(error)
      if case let .server(refusal) = error {
        timedOutResumeClaim = refusal.resumeClaimToCancel
      }
      return false
    }
  }

  public func cancelResumeClaim(_ id: UUID) async {
    guard !starting else { return }
    starting = true
    defer { starting = false }
    do {
      try await destination.client.cancelResumeClaim(id)
      error = "Pending resume cancelled. Check the inbox before starting again."
    } catch {
      self.error = Self.message(error)
    }
  }

  private func invalidateOptions() {
    timedOutResumeClaim = nil
    loadGeneration += 1
    options = nil
    target = nil
    conversationId = ""
    loading = false
    error = nil
  }

  private static func message(_ error: ConnectionError) -> String {
    if case let .server(value) = error, !value.message.isEmpty {
      return String(value.message.prefix(500))
    }
    return error.message
  }
}

private extension StartSessionModel {
  var resumeCommandFragment: String {
    guard !conversationId.isEmpty else { return "" }
    switch agent {
    case .claude: return " --resume " + conversationId
    case .codex: return " resume " + conversationId
    case .pi, .opencode: return " --session " + conversationId
    }
  }
}
