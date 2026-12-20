import Foundation
import Observation
import TamokClient
import TamokProtocol

@Observable
final class Workspace {
  let local: LocalWorkspace?
  private(set) var hosts: [WorkspaceHost]
  @ObservationIgnored private lazy var session = WorkspaceNetwork.makeSession()
  private let makeTransport: WorkspaceTransport.Factory
  private let records: (any WorkspaceRecordStoring)?
  /// Nil for in-memory fixtures. Disposable launches pass their own suite.
  let defaults: UserDefaults?
  private let fixtureLaunch: Bool
  private var layoutKey: String {
    fixtureLaunch ? "workspace.fixtureLayout" : "workspace.pairedLayout"
  }

  private var inventoryUnavailable = false
  private(set) var storageMessage: String?
  var canRemember: Bool {
    records != nil && !inventoryUnavailable
  }

  var started = false
  var showingReaders = false
  /// PR state and checks for every checkout row (`WorktreePullRequests.swift`).
  let pullRequests: WorktreePullRequests
  let inspector: WorkspaceInspector
  let localAgentMarks: LocalInstalledAgentMarks
  let undoClose = WorkspaceUndoCloseStore()
  let repoScripts: TamokRepoScriptRunner
  let worktreeArchive: WorktreeArchiveStore
  var askedAboutPullRequests = false
  var localGitHubLookups: Bool?
  /// In-flight local GitHub lookup toggle while awaiting loopback host confirmation.
  var pendingGitHubLookups: Bool?
  var savedGitHubLookups: Bool?
  @ObservationIgnored var pullRequestSwitchReadAt = Date.distantPast
  /// The Rename Tab or Close Tab? sheet and its tab (TAM-122), and the apps Open In offers (TAM-180).
  var tabSheet: TabSheet?
  /// Loaded by the title bar's Open In button, which shows whenever local terminals do.
  @ObservationIgnored var openIn = OpenInCatalog()
  /// Tabs popped out into their own native windows (`WorkspaceDetachedWindows.swift`), keyed by `pane.id`.
  var detachedTabs: [UUID: DetachedTab] = [:]
  @ObservationIgnored var explicitlyClosedDetachedIDs: Set<UUID> = []
  @ObservationIgnored var openDetachedWindow: ((UUID) -> Void)?
  @ObservationIgnored var bringMainWindowToFront: (() -> Void)?
  @ObservationIgnored var isTerminating = false
  @ObservationIgnored var lastAcceptedTabDropID: UUID?
  var contexts = WorkspaceContexts()
  /// Desktop notifications, the Dock badge and per-tab mute and unread (`WorkspaceNotifications.swift`).
  var notifications: WorkspaceNotifications?
  /// Opt-in built-in voice dictation, auto-send, and Read Aloud (`WorkspaceVoiceController.swift`, off by default).
  @ObservationIgnored lazy var voice = WorkspaceVoiceController(
    settings: WorkspaceVoiceSettings.shared(for: defaults ?? local?.defaults ?? .standard),
    workspace: self
  )
  var layout: WorkspaceLayout {
    get { contexts.current }
    set {
      let previous = layout
      contexts.current = newValue
      for key in Set(previous.panes.compactMap(\.key)).subtracting(newValue.panes.compactMap(\.key)) {
        if let shell = localShell(key), !isDetached(key), !undoClose.isRetained(shellID: shell.id) {
          local?.closeAttachment(shell.id)
        }
      }
      selectionChanged()
    }
  }

  func selectionChanged() {
    displayLocal()
    if started {
      saveLayout()
    }
    updateReaders()
    voice.handleSelectionChanged()
  }

  var selection: HostSessionKey? {
    layout.focused?.key
  }

  static var fixtures: [FixtureMachine] {
    [FixtureMachine(id: "ridge", name: "Ridge"), FixtureMachine(id: "valley", name: "Valley")]
  }

  init(
    makeTransport: @escaping WorkspaceTransport.Factory = WorkspaceTransport.init(record:session:),
    fixtures: [FixtureMachine] = [], records: (any WorkspaceRecordStoring)? = nil,
    defaults: UserDefaults? = nil, local: LocalWorkspace? = nil,
    pullRequests: WorktreePullRequests = WorktreePullRequests(lookup: nil),
    inspector: WorkspaceInspector = WorkspaceInspector(), localAgentMarks: LocalInstalledAgentMarks = .shared
  ) {
    self.local = local
    self.pullRequests = pullRequests
    self.inspector = inspector
    self.localAgentMarks = localAgentMarks
    self.records = records
    self.defaults = defaults
    let storeDefaults = defaults ?? local?.defaults ?? .standard
    repoScripts = TamokRepoScriptRunner(defaults: storeDefaults)
    worktreeArchive = WorktreeArchiveStore(defaults: storeDefaults)
    localGitHubLookups = defaults?.object(forKey: Self.localGitHubLookupsKey) as? Bool
    self.makeTransport = makeTransport
    fixtureLaunch = !fixtures.isEmpty
    hosts = fixtures.map(WorkspaceHost.init)
    local?.onExternalRostaDiscovered = { [weak self] in self?.registerExternalRostaTabs($0) }
  }

  func start(restoring saved: String?) async {
    showingReaders = true
    guard !started else {
      displayLocal()
      updateReaders()
      return
    }
    started = true
    if let records {
      do {
        hosts += try records.load().map { pairedHost($0, remembered: true) }
      } catch {
        inventoryUnavailable = true
        storageMessage = "Saved hosts could not be loaded. Check Keychain access and reopen the workspace."
      }
    }
    let previous = defaults?.string(forKey: layoutKey)
    let archive = defaults?.data(forKey: layoutKey + ".contexts")
    let savedContexts = WorkspaceContexts.read(archive)
    if let archive, savedContexts == nil {
      defaults?.set(archive, forKey: layoutKey + ".unreadableContexts")
      storageMessage = "The saved workspace layout could not be read. A recovery copy was kept on this Mac."
    }
    var restored = savedContexts ?? WorkspaceContexts(
      migrating: WorkspaceLayout.restored(from: previous ?? saved), local: local
    )
    if !inventoryUnavailable {
      let before = restored.paired
      restored.paired.clearKeys { host($0) == nil && !(local != nil && $0 == LocalWorkspace.hostID) }
      if previous != nil || archive != nil, before != restored.paired, records != nil {
        storageMessage = "A saved host is missing from Keychain. Use Add Remote Mac to pair it again."
      }
    }
    contexts = restored
    if let path = contexts.path {
      local?.select(path)
    }
    selectionChanged()
    for host in hosts where self.host(host.id) === host {
      await host.setConnected(true)
    }
  }

  func openFixtures() async {
    guard !hosts.contains(where: { $0.endpoint == nil }) else { return }
    let fixtures = Self.fixtures.map(WorkspaceHost.init)
    hosts += fixtures
    updateReaders()
    for host in fixtures {
      await host.setConnected(true)
    }
  }

  enum PairOutcome {
    case connected, storageFailure
  }

  @discardableResult
  func pair(address: String, code: String, remember: Bool = false) async throws(PairingError) -> PairOutcome {
    guard let endpoint = try? HostEndpoint(userInput: address) else { throw .invalidHostURL }
    if remember, !canRemember {
      return .storageFailure
    }
    let reply = try await PairingClient(session: session).pair(
      endpoint: endpoint,
      code: code,
      deviceName: "Tamok Workspace"
    )
    let existing = hosts.firstIndex { $0.endpoint == endpoint }
    let id = existing.map { hosts[$0].id } ?? HostRecord.newID()
    let record = HostRecord(
      id: id,
      endpoint: endpoint,
      deviceId: reply.deviceId,
      token: reply.token,
      hostName: String(reply.hostName.prefix(64)),
      pairedAt: Date()
    )
    do {
      if remember {
        try records?.save(record)
      } else if let existing, hosts[existing].remembered {
        try records?.delete(id: id)
      }
    } catch {
      return .storageFailure
    }
    let saved = SavedWorkspaceHost(id: id, endpoint: endpoint, record: record)
    let paired = pairedHost(saved, remembered: remember)
    if let existing {
      let old = hosts[existing]
      hosts[existing] = paired
      old.readSessions([])
      await old.setConnected(false)
    } else {
      hosts.append(paired)
    }
    if !inventoryUnavailable {
      storageMessage = nil
    }
    saveLayout()
    updateReaders()
    if host(id) === paired {
      await paired.setConnected(true)
    }
    return .connected
  }

  private func pairedHost(_ saved: SavedWorkspaceHost, remembered: Bool) -> WorkspaceHost {
    WorkspaceHost(saved: saved, remembered: remembered, session: session, makeTransport: makeTransport)
  }

  func forget(_ host: WorkspaceHost) async {
    guard host.endpoint != nil, hosts.contains(where: { $0 === host }) else { return }
    if host.remembered {
      do {
        try records?.delete(id: host.id)
      } catch {
        storageMessage = "Could not forget this host. Check Keychain access and try again."
        return
      }
    }
    if !inventoryUnavailable {
      storageMessage = nil
    }
    hosts.removeAll { $0 === host }
    contexts.paired.clearKeys { $0 == host.id }
    clearDetachedTabs(forHost: host.id)
    selectionChanged()
    host.readSessions([])
    await host.setConnected(false)
  }

  func saveLayout() {
    guard let defaults else { return }
    var durable = contextsIncludingDetached()
    durable.paired.clearKeys { id in
      if local != nil, id == LocalWorkspace.hostID {
        return false
      }
      guard let host = host(id) else { return !inventoryUnavailable }
      return !host.remembered && !(fixtureLaunch && host.endpoint == nil)
    }
    defaults.set(try? JSONEncoder().encode(durable), forKey: layoutKey + ".contexts")
  }

  func host(_ id: String) -> WorkspaceHost? {
    hosts.first { $0.id == id }
  }

  var managedShellHosts: [WorkspaceHost] {
    hosts.filter(\.canStartManagedShell)
  }

  var inbox: MergedInbox {
    InboxMerge.merge(hosts.map { host in
      HostInboxSource(
        host: host.identity, sessions: host.enabled && host.store.connection.isLive ? host.store.inbox : [],
        catalog: nil
      )
    })
  }

  func groups(in mode: InboxMode, inbox: MergedInbox) -> [InboxGroup] {
    InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog, preferences: InboxPreferences(mode: mode),
      now: Date(), hosts: inbox.hosts
    )
  }
}

extension Workspace {
  var detail: WorkspaceDetail? {
    detail(for: selection)
  }

  func detail(for key: HostSessionKey?) -> WorkspaceDetail? {
    guard let key, let host = host(key.hostId), host.enabled, host.store.connection.isLive,
          let session = host.store.sessions[key.sessionId] else { return nil }
    return WorkspaceDetail(
      host: host.identity, session: session, entries: host.store.transcript(for: key.sessionId),
      screen: host.store.screens[key.sessionId].map { VTSanitizer.plainText($0.vt) }
    )
  }

  var folderContext: String? {
    contexts.path
  }

  var unlistedFolders: [String] {
    guard let local else { return [] }
    let listed = local.repos.flatMap { [$0.id] + ($0.worktrees ?? []).map(\.path) }
    return Set(local.sessions.map(\.folder)).union(contexts.folders.keys)
      .subtracting(listed).filter { !local.isHiddenPlace($0) }.sorted()
  }

  var windowTitle: String {
    guard let path = contexts.path else { return "Tamok Workspace" }
    if let tree = local?.selectedRepository?.worktrees?.first(where: { !$0.isMain && $0.path == path }) {
      return tree.branch ?? URL(filePath: path).lastPathComponent
    }
    return URL(filePath: path).lastPathComponent
  }

  func select(_ key: HostSessionKey?) {
    if let key, let detached = detachedTabs.values.first(where: { $0.pane.key == key }) {
      openDetachedWindow?(detached.id)
      return
    }
    guard key != selection else { return }
    if let shell = localShell(key), let key {
      chooseFolder(shell.folder)
      var next = layout
      if let pane = next.panes.first(where: { $0.key == key }) {
        next.focus(pane.id)
      } else {
        next.open(key)
      }
      layout = next
    } else {
      if key != nil {
        showPairedReaders()
      }
      layout.select(key)
    }
  }

  func showPairedReaders() {
    guard contexts.path != nil else { return }
    contexts.path = nil
    selectionChanged()
  }

  static func key(for id: UUID) -> HostSessionKey {
    HostSessionKey(hostId: LocalWorkspace.hostID, sessionId: id.uuidString)
  }

  func localShell(_ key: HostSessionKey?) -> LocalShell? {
    guard let key, key.hostId == LocalWorkspace.hostID else { return nil }
    return local?.sessions.first { $0.id.uuidString == key.sessionId }
  }

  func chooseFolder(_ path: String) {
    guard let local else { return }
    local.select(path)
    contexts.path = path
    selectionChanged()
  }

  /// Back and Forward (TAM-111): the folder or paired readers the main area showed before, skipping missing folders.
  func navigate(back: Bool) {
    guard contexts.travel(back: back, usable: placeExists) else { return }
    if let path = contexts.path {
      local?.select(path)
    }
    selectionChanged()
  }

  func canNavigate(back: Bool) -> Bool {
    (back ? contexts.back : contexts.forward).contains { $0 != contexts.path && placeExists($0) }
  }

  /// Since when a checkout's activity is unseen (TAM-197), or nil while it is open in the main area.
  func seen(_ folder: String) -> Date? {
    contexts.seen(folder)
  }

  private func placeExists(_ path: String?) -> Bool {
    path.map { local != nil && LocalRepositories.directoryExists($0) } ?? true
  }

  func openLocalTab(_ shell: LocalShell, in split: UUID? = nil) {
    if contexts.path != shell.folder {
      chooseFolder(shell.folder)
    }
    // One layout transition for the new attachment, keeping the previous tab.
    layout.open(Self.key(for: shell.id), in: split)
  }
}

struct WorkspaceDetail {
  let host: InboxHost
  let session: SessionSummary
  let entries: [TranscriptEntry]
  let screen: String?
}
