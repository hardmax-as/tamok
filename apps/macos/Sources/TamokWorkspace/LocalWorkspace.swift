import AppKit
import Darwin
import Observation
import TamokProtocol

@Observable
final class LocalWorkspace {
  static let hostID = "this-mac"
  let home: URL
  private let candidates: [String]?
  private let bundledHost: BundledHostInstallation?
  static let hiddenFoldersKey = "local.hiddenFolders"
  static let terminalBackendKey = "local.terminalBackend"
  let defaults: UserDefaults
  private let hostDirectory: URL
  private let development: URL
  let environment: [String: String]
  let agentDirectories: [String]
  let places: SidebarPlaces
  let repositoryPreferences: WorkspaceRepositoryPreferencesStore
  let repositorySettings: WorkspaceRepositorySettingsStore
  let loginShell: String
  var added: [String]
  var hiddenPlaces: Set<String>
  @ObservationIgnored var terminalBackdrop: WorkspaceBackdrop = .tamokdalen
  @ObservationIgnored var terminalContrast: TerminalContrastLevel = .standard
  @ObservationIgnored var terminalReduceTransparency = false
  @ObservationIgnored var terminalFontSize: CGFloat = WorkspaceAppearanceStore.defaultTerminalFontSize
  @ObservationIgnored var terminalPreferences = TerminalPreferencesSnapshot.default
  private(set) var revision = 0
  private var repositoryRevision = 0
  /// The first supported zmx installation: zmx terminals start there.
  private(set) var backend: ZmxInstallation?
  /// The resolved Tamok Rosta toolchain (`tamok-keeper` + `rosta`/`tamok-host`).
  private(set) var rosta: RostaInstallation?
  /// The user's preferred local terminal backend, persisted in `UserDefaults` (`"local.terminalBackend"`).
  var preferredBackend: LocalTerminalBackend {
    didSet {
      defaults.set(preferredBackend.rawValue, forKey: Self.terminalBackendKey)
      if ready {
        backendMessage = startUnavailableMessage
      }
    }
  }

  /// Effective backend used for new terminals. Tamok Rosta is the default with no automatic fallback to `zmx`;
  /// `zmx` is used for new terminals only when explicitly selected.
  var activeStartBackend: LocalTerminalBackend? {
    switch preferredBackend {
    case .rosta:
      rosta != nil ? .rosta : nil
    case .zmx:
      backend != nil ? .zmx : nil
    }
  }

  private var startUnavailableMessage: String? {
    guard activeStartBackend == nil else { return nil }
    switch preferredBackend {
    case .rosta:
      return LocalRosta.installHint
    case .zmx:
      return "zmx is not installed. Switch back to rosta in Settings or install zmx to start terminals."
    }
  }

  /// True when the selected local terminal backend is available for starting new terminals.
  var canStart: Bool {
    activeStartBackend != nil
  }

  /// Every supported zmx installation. A restored zmx tab attaches through the one that holds its daemon's socket.
  private(set) var installations: [ZmxInstallation] = []
  /// Agent conversation titles by shell, kept by `observeTitle` (LocalWorkspace+Titles.swift).
  var conversationTitles: [UUID: String] = [:]
  var attachments: [UUID: LocalTerminal] = [:]
  @ObservationIgnored var attachmentChecks: [UUID: Task<Void, Never>] = [:]
  var aliases: [UUID: URL] = [:]
  /// Shells whose daemon is gone (`attach`). Their tabs offer New Terminal and Close Tab, never Resume.
  private var ended: Set<UUID> = []
  /// Shells whose viewer exited or could not start. They reattach only through Resume Terminal.
  @ObservationIgnored var waitingForResume: Set<UUID> = []
  /// Rosta viewers being reattached after their keeper dropped them (`LocalRosta+Reattach.swift`).
  @ObservationIgnored var rostaReattach: [UUID: LocalRostaReattach] = [:]
  /// The splits' shells from the last `display`, attached once a backend is found.
  @ObservationIgnored var displayed: (visible: [UUID], focused: UUID?) = ([], nil)
  /// Shells currently mounted in detached windows, where key-window state gates keyboard input.
  @ObservationIgnored var detachedShellIDs: Set<UUID> = []
  @ObservationIgnored var pendingSockets: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored let checkoutRefresh = CheckoutRefresh()
  /// Called when `refresh()` discovers live external Rosta sessions so Workspace can register unfocused tabs.
  @ObservationIgnored var onExternalRostaDiscovered: (([LocalShell]) -> Void)?
  @ObservationIgnored let rostaState = LocalRostaState()

  var isStartingTerminal: Bool {
    !pendingSockets.isEmpty
  }

  func isStarting(_ id: UUID) -> Bool {
    pendingSockets[id] != nil
  }

  func finishStartingTerminals() async {
    while let task = pendingSockets.values.first {
      await task.value
    }
  }

  private(set) var repos: [RepoEntry] = []
  /// Uncommitted line counts by checkout path. A checkout without a readable HEAD has no entry.
  var changes: [String: LineChanges] = [:]
  private(set) var sessions: [LocalShell]
  var folder: String
  private(set) var activeID: UUID?
  private(set) var terminal: LocalTerminal?
  private(set) var backendMessage: String?
  var message: String?
  private(set) var phoneUnavailable = false
  private(set) var ready = false

  init(
    defaults: UserDefaults, home: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    loginShell: String? = nil, zmxCandidates: [String]? = nil, agentDirectories: [String]? = nil,
    bundledHost: BundledHostInstallation? = BundledHostInstallation.current
  ) {
    self.agentDirectories = agentDirectories ?? LocalAgentProgram.directories(home: home, path: environment["PATH"])
    self.home = home
    candidates = zmxCandidates
    self.bundledHost = bundledHost
    hostDirectory = environment["TAMOK_DATA_DIR"].map { URL(fileURLWithPath: $0) } ?? home
      .appending(path: "Library/Application Support/Tamok")
    self.defaults = defaults
    preferredBackend = defaults.string(forKey: Self.terminalBackendKey)
      .flatMap(LocalTerminalBackend.init(rawValue:)) ?? .rosta
    places = SidebarPlaces(defaults: defaults)
    repositoryPreferences = WorkspaceRepositoryPreferencesStore(defaults: defaults)
    repositorySettings = WorkspaceRepositorySettingsStore(defaults: defaults)
    development = home.appending(path: "development")
    self.environment = LocalShellEnvironment.filter(environment)
    self.loginShell = loginShell ?? getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? "/bin/zsh"
    added = defaults.stringArray(forKey: "local.folders") ?? []
    hiddenPlaces = Set((defaults.stringArray(forKey: Self.hiddenFoldersKey) ?? []).map(LocalRepositories.resolvedPath))
    folder = defaults.string(forKey: "local.selection") ?? home.path
    sessions = defaults.data(forKey: "local.sessions")
      .flatMap { try? JSONDecoder().decode([LocalShell].self, from: $0) } ?? []
  }

  func refresh() async {
    revision += 1
    let current = revision
    async let foundZmx = LocalZmx.resolveAll(home: home, environment: environment, candidates: candidates)
    async let foundRosta = LocalRosta.resolveAsync(
      home: home, hostConfigDirectory: hostConfigDirectory, environment: environment, bundledHost: bundledHost
    )
    let (zmxList, rostaInstallation) = await (foundZmx, foundRosta)
    guard revision == current else { return }
    installations = zmxList
    backend = zmxList.first
    rosta = rostaInstallation
    backendMessage = startUnavailableMessage
    ready = true
    attachVisible()
    for check in attachmentChecks.values {
      await check.value
    }
    await refreshRepositories()
    watchRostaFolders()
    await syncExternalRostaSessions(expectedRevision: current)
    // The distribution checks its own registered helper in Local Host Setup.
    guard bundledHost == nil else { return }
    let reachable = await LocalHostHealth.reachable(directory: hostDirectory)
    if revision == current {
      phoneUnavailable = !reachable
    }
  }

  /// The folder holding config.json of the host on this Mac: the bundled helper's, else the developer host's.
  var hostConfigDirectory: URL {
    bundledHost.map {
      $0.home.appending(path: "Library/Application Support/\($0.identifier)/Host")
    } ?? hostDirectory
  }

  func refreshRepositories() async {
    repositoryRevision += 1
    let current = repositoryRevision
    let discovered = await LocalRepositories.read(
      development: development, added: added, selection: folder, hidden: hiddenPlaces
    )
    if repositoryRevision == current {
      repos = discovered
      pruneHiddenWorktrees(in: discovered)
    }
  }

  /// `script` runs through the login shell, as when the user chooses Open in $EDITOR. `resume` continues that agent
  /// conversation instead of starting a new one (TAM-225).
  func start(
    in path: String? = nil, agent: LocalAgentProgram? = nil, script: String? = nil,
    resume: SupaCodeConversation? = nil
  ) -> LocalShell? {
    let folder = path ?? folder
    guard let chosen = activeStartBackend, resume == nil || resume?.agent.startAgent == agent?.agent else { return nil }
    guard LocalRepositories.directoryExists(folder) else {
      message = "This folder is unavailable. Choose an existing working folder."
      return nil
    }
    guard agent != nil || FileManager.default.isExecutableFile(atPath: loginShell) else {
      message = "Your login shell is unavailable. Restore the shell configured for your macOS account."
      return nil
    }
    switch chosen {
    case .rosta:
      guard let rosta else { return nil }
      return startRosta(in: folder, rosta: rosta, agent: agent, script: script, resume: resume)
    case .zmx:
      guard let backend else { return nil }
      return startZmx(in: folder, backend: backend, agent: agent, script: script, resume: resume)
    }
  }

  func appendSession(_ shell: LocalShell) {
    sessions.append(shell)
    save()
  }

  func recordSocket(_ identity: SocketIdentity, for id: UUID) -> LocalShell? {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return nil }
    sessions[index].socket = identity
    save()
    return sessions[index]
  }

  func markEnded(_ id: UUID) {
    ended.insert(id)
  }

  /// Names a session's tab (TAM-122); a blank name shows the folder's name again. The name stays with the record.
  func rename(_ id: UUID, to name: String) {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    sessions[index].customTitle = LocalShell.tabName(name)
    save()
  }

  /// Persists the last observed agent/OSC title so unvisited tabs retain their titles across restarts and updates.
  func recordObservedTitle(_ title: String?, for id: UUID) {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    let sanitized = title.flatMap(LocalShell.tabName)
    guard sessions[index].lastObservedTitle != sanitized else { return }
    sessions[index].lastObservedTitle = sanitized
    save()
  }

  /// Keeps imported SupaCode tabs (TAM-225) with the other sessions. Their viewers attach once displayed.
  func addImported(_ shells: [LocalShell]) {
    guard !shells.isEmpty else { return }
    sessions += shells
    save()
  }

  private func save() {
    defaults.set(try? JSONEncoder().encode(sessions), forKey: "local.sessions")
  }
}

/// Viewer attachments: one `zmx attach` client per shell, its terminal view, and which one takes input.
/// Closing an attachment ends only the viewer; the daemon keeps the shell or agent running.
extension LocalWorkspace {
  /// A shell's live viewer, if this session attached one.
  func attachment(for id: UUID) -> LocalTerminal? {
    attachments[id]
  }

  /// The shell's daemon is gone: its socket was removed or replaced, or nothing listens on it any more.
  func hasEnded(_ shell: LocalShell) -> Bool {
    ended.contains(shell.id)
  }

  /// Shows the splits' shells. A visible shell without a viewer gets one, such as a tab restored after a
  /// relaunch or a reopened window, unless its viewer exited in this window or its daemon is gone. Attaching
  /// only views: the focused split's terminal is the only input target, and nothing is typed on restore.
  func display(visible: [UUID], focused: UUID?) {
    displayed = (visible, focused)
    attachVisible()
    show(focused)
  }

  /// Start the compatibility check for each visible shell that needs a viewer.
  private func attachVisible() {
    guard canStart || !installations.isEmpty || rosta != nil else { return }
    for id in displayed.visible where attachments[id] == nil && !ended.contains(id) && !waitingForResume.contains(id)
      && pendingSockets[id] == nil
    {
      if let shell = sessions.first(where: { $0.id == id }) {
        attach(shell, show: false)
      }
    }
  }

  func resume(_ shell: LocalShell) {
    waitingForResume.remove(shell.id)
    if attachments[shell.id] != nil {
      show(shell.id); return
    }
    let hasBackend = shell.effectiveBackend == .rosta ? rosta?.serving(shell) != nil : backend != nil
    guard hasBackend, shell.socket != nil else {
      message = "This terminal is unavailable. Select its worktree to start a new session."
      return
    }
    attach(shell, show: true)
  }

  /// Attaches a viewer to the shell's original daemon, or records why it cannot.
  private func attach(_ shell: LocalShell, show: Bool) {
    if shell.effectiveBackend == .rosta {
      attachRosta(shell, show: show)
    } else {
      attachZmx(shell, show: show)
    }
  }

  func makeTerminalView(for shell: LocalShell, show: Bool) -> LocalTerminal {
    let view = LocalTerminal()
    applyActiveTheme(to: view)
    attachments[shell.id] = view
    if show {
      self.show(shell.id)
    }
    view.acceptsInput = { [weak self, weak view] in
      guard let self, let view, attachments[shell.id] === view else { return false }
      return detachedShellIDs.contains(shell.id)
        ? view.window?.isKeyWindow == true
        : (activeID == shell.id && terminal === view)
    }
    view.answersQueries = { [weak self, weak view] in self?.attachment(for: shell.id) === view }
    message = nil
    observeTitle(shell)
    view.didExit = { [weak self, weak view] in
      guard let self, let view, attachments[shell.id] === view else { return }
      if let refusal = rostaRefusalMessage(for: shell, view: view) {
        viewerEnded(shell, message: refusal)
      } else {
        viewerEnded(shell)
      }
    }
    return view
  }

  /// The viewer ended for good. Its tab offers Resume Terminal.
  func viewerEnded(
    _ shell: LocalShell,
    message text: String = "Terminal disconnected. Choose Resume Terminal to reconnect if the child is still running."
  ) {
    if activeID == shell.id {
      message = text
    }
    waitingForResume.insert(shell.id)
    closeAttachment(shell.id)
  }

  /// Makes the focused split's terminal the input target. The others keep drawing but never accept input.
  func show(_ id: UUID?) {
    let previous = terminal
    terminal = id.flatMap { attachments[$0] }
    activeID = terminal == nil ? nil : id
    guard previous !== terminal else {
      terminal?.titles.validateForegroundAsync()
      return
    }
    previous?.yieldKeyboard()
    terminal?.takeKeyboard()
    terminal?.titles.validateForegroundAsync()
  }

  func closeAttachment(_ id: UUID) {
    attachmentChecks.removeValue(forKey: id)?.cancel()
    rostaReattach[id] = nil
    conversationTitles[id] = nil
    let view = attachments.removeValue(forKey: id)
    view?.didExit = nil
    view?.terminate() // Only our attachment. The daemon owns the shell.
    if activeID == id {
      show(nil)
    }
    if let alias = aliases.removeValue(forKey: id) {
      try? FileManager.default.removeItem(at: alias)
    }
  }

  /// The window closed. Reopening it attaches the visible shells again and checks each daemon anew.
  func detach() {
    for id in Set(attachments.keys).union(attachmentChecks.keys) {
      closeAttachment(id)
    }
    displayed = ([], nil)
    waitingForResume.removeAll()
    ended.removeAll()
  }
}
