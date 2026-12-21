import Darwin
import Foundation
import TamokProtocol

/// Which local terminal multiplexer starts new terminals in Tamok Workspace.
nonisolated enum LocalTerminalBackend: String, Codable, CaseIterable, Sendable, Identifiable {
  case rosta
  case zmx

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .rosta: "rosta (Default)"
    case .zmx: "zmx"
    }
  }

  var shortTitle: String {
    switch self {
    case .rosta: "rosta"
    case .zmx: "zmx"
    }
  }
}

/// A resolved local Tamok Rosta toolchain (`tamok-keeper` + `rosta` / `tamok-host`) and its private session root.
nonisolated struct RostaInstallation: Equatable, Sendable {
  let keeperExecutable: String
  let rostaExecutable: String
  let usesSubcommand: Bool
  let sessionsDirectory: URL
  /// The other rosta session folder Workspace also watches (`LocalRosta.companionSessionsDirectories`).
  var companionDirectories: [URL] = []

  func sessionDirectory(for name: String) -> URL {
    sessionsDirectory.appending(path: name, directoryHint: .isDirectory)
  }

  func socketPath(for name: String) -> String {
    sessionDirectory(for: name).appending(path: "keeper.v1").path
  }

  func attachArguments(for name: String) -> [String] {
    usesSubcommand ? ["rosta", "attach", name] : ["attach", name]
  }
}

nonisolated enum LocalRosta {
  static let installHint =
    "Install rosta (tamok-keeper and tamok-host) or zmx \(ZmxInstallation.supportedVersions) in ~/.local/bin, "
      + "then choose Refresh."

  /// Matches `KeeperStart.allocatorSettings` so workspace-launched keepers keep the same low resident memory.
  static let allocatorSettings = [
    "MallocMaxMagazines": "1",
    "MallocSpaceEfficient": "1",
    "LIBDISPATCH_CONTINUATION_ALLOCATOR": "0",
  ]

  enum DirectoryError: Error {
    case invalidPath
    case symlinkNotAllowed
    case creationFailed(Int32)
    case insecurePermissions
  }

  static func resolve(
    home: URL, hostConfigDirectory: URL, environment: [String: String],
    bundledHost: BundledHostInstallation? = BundledHostInstallation.current
  ) -> RostaInstallation? {
    guard let keeper = resolveKeeperExecutable(home: home, environment: environment, bundledHost: bundledHost),
          let rosta = resolveRostaExecutable(home: home, environment: environment, bundledHost: bundledHost)
    else { return nil }
    let sessionsDirectory = resolveSessionsDirectory(hostConfigDirectory: hostConfigDirectory, environment: environment)
    let usesSubcommand = URL(fileURLWithPath: rosta).lastPathComponent != "rosta"
    return RostaInstallation(
      keeperExecutable: keeper, rostaExecutable: rosta,
      usesSubcommand: usesSubcommand, sessionsDirectory: sessionsDirectory,
      companionDirectories: companionSessionsDirectories(
        hostConfigDirectory: hostConfigDirectory, environment: environment
      )
    )
  }

  @concurrent static func resolveAsync(
    home: URL, hostConfigDirectory: URL, environment: [String: String],
    bundledHost: BundledHostInstallation? = BundledHostInstallation.current
  ) async -> RostaInstallation? {
    resolve(home: home, hostConfigDirectory: hostConfigDirectory, environment: environment, bundledHost: bundledHost)
  }

  static func resolveKeeperExecutable(
    home: URL, environment: [String: String],
    bundledHost: BundledHostInstallation? = BundledHostInstallation.current
  ) -> String? {
    if let override = environment["TAMOK_KEEPER_EXECUTABLE"], !override.isEmpty {
      let expanded = (override as NSString).expandingTildeInPath
      return isRegularExecutableFile(expanded) ? expanded : nil
    }
    var candidates: [String] = []
    if let bundledHost {
      candidates.append(
        bundledHost.app.appending(path: "Contents/Helpers/TamokHost.app/Contents/MacOS/tamok-keeper").path
      )
    }
    candidates.append(home.appending(path: ".local/bin/tamok-keeper").path)
    return candidates.first(where: isRegularExecutableFile)
  }

  static func resolveRostaExecutable(
    home: URL, environment: [String: String],
    bundledHost: BundledHostInstallation? = BundledHostInstallation.current
  ) -> String? {
    if let override = environment["TAMOK_ROSTA_EXECUTABLE"], !override.isEmpty {
      let expanded = (override as NSString).expandingTildeInPath
      return isRegularExecutableFile(expanded) ? expanded : nil
    }
    var candidates: [String] = []
    if let bundledHost {
      candidates.append(bundledHost.helper.path)
    }
    candidates.append(home.appending(path: ".local/bin/rosta").path)
    candidates.append(home.appending(path: ".local/bin/tamok-host").path)
    return candidates.first(where: isRegularExecutableFile)
  }

  static func resolveSessionsDirectory(hostConfigDirectory: URL, environment: [String: String]) -> URL {
    let explicit = [environment["TAMOK_KEEPER_ONLY_DIRECTORY"], environment["TAMOK_KEEPER_DIRECTORY"]]
      .compactMap(\.self).first { !$0.isEmpty }
    let raw = explicit.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
      ?? hostConfigDirectory.appending(path: "rosta", directoryHint: .isDirectory)
    return canonicalParentURL(for: raw)
  }

  /// Resolves symlinks on existing ancestors (such as `/tmp` -> `/private/tmp`) via POSIX `realpath` without following
  /// a symlink at the target path itself, so `KeeperDirectory` (`O_NOFOLLOW` per component) accepts it while a
  /// symlinked
  /// leaf is caught.
  static func canonicalParentURL(for url: URL) -> URL {
    let standardized = url.standardizedFileURL
    let leaf = standardized.lastPathComponent
    let parent = standardized.deletingLastPathComponent()
    guard !leaf.isEmpty, leaf != "/" else { return standardized }
    let resolvedParent: URL = if FileManager.default.fileExists(atPath: parent.path) {
      URL(fileURLWithPath: LocalRepositories.resolvedPath(parent.path), isDirectory: true)
    } else {
      canonicalParentURL(for: parent)
    }
    return resolvedParent.appending(path: leaf, directoryHint: .isDirectory)
  }

  static func isRegularExecutableFile(_ path: String) -> Bool {
    guard path.hasPrefix("/") else { return false }
    var info = stat()
    guard stat(path, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFREG,
          FileManager.default.isExecutableFile(atPath: path)
    else { return false }
    return true
  }

  /// Creates `directory` with mode `0700` without following symlinks on the target component.
  static func ensurePrivateDirectory(_ directory: URL) throws {
    let path = directory.path
    guard path.hasPrefix("/"), path != "/" else { throw DirectoryError.invalidPath }
    let parent = directory.deletingLastPathComponent()
    if !FileManager.default.fileExists(atPath: parent.path) {
      try FileManager.default.createDirectory(
        at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
      )
    }
    try createOrValidateDirectoryNode(at: path)
    let fd = open(path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else {
      throw errno == ELOOP ? DirectoryError.symlinkNotAllowed : DirectoryError.creationFailed(errno)
    }
    defer { close(fd) }
    var verified = stat()
    guard fstat(fd, &verified) == 0, verified.st_uid == getuid() else { throw DirectoryError.insecurePermissions }
    if (verified.st_mode & 0o777) != 0o700, fchmod(fd, 0o700) != 0 {
      throw DirectoryError.insecurePermissions
    }
  }

  private static func createOrValidateDirectoryNode(at path: String) throws {
    var info = stat()
    if lstat(path, &info) == 0 {
      if (info.st_mode & S_IFMT) == S_IFLNK {
        throw DirectoryError.symlinkNotAllowed
      }
      guard (info.st_mode & S_IFMT) == S_IFDIR else { throw DirectoryError.insecurePermissions }
      return
    }
    guard errno == ENOENT, mkdir(path, 0o700) == 0 || errno == EEXIST else {
      throw DirectoryError.creationFailed(errno)
    }
  }

  /// Atomically reserves `<sessionsDirectory>/<name>` with mode `0700`, never following symlinks.
  static func reserveSessionDirectory(named name: String, in sessionsDirectory: URL) throws -> URL {
    try ensurePrivateDirectory(sessionsDirectory)
    let sessionDirectory = sessionsDirectory.appending(path: name, directoryHint: .isDirectory)
    guard mkdir(sessionDirectory.path, 0o700) == 0 else {
      throw DirectoryError.creationFailed(errno)
    }
    let fd = open(sessionDirectory.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else {
      rmdir(sessionDirectory.path)
      throw DirectoryError.creationFailed(errno)
    }
    defer { close(fd) }
    var verified = stat()
    guard fstat(fd, &verified) == 0, verified.st_uid == getuid(), (verified.st_mode & 0o777) == 0o700 else {
      rmdir(sessionDirectory.path)
      throw DirectoryError.insecurePermissions
    }
    return sessionDirectory
  }

  /// Sanitized environment passed to `tamok-keeper`, mirroring `KeeperStart.keeperEnvironment`.
  static func keeperEnvironment(_ environment: [String: String]) -> [String: String] {
    var allowed: Set = [
      "TAMOK_KEEPER_HISTORY_ROOT", "TAMOK_KEEPER_HISTORY_BYTES",
      "TAMOK_WORKTREE_PATH", "TAMOK_ROOT_PATH",
      "LANG", "ZDOTDIR",
    ]
    #if TAMOK_KEYBOARD_FIXTURE
      if environment["TAMOK_DISPOSABLE_WORKSPACE"] != nil {
        allowed.insert("TB_RUN_ID")
      }
    #endif
    return environment.filter { key, _ in allowed.contains(key) || key.hasPrefix("LC_") }
      .merging(allocatorSettings) { _, setting in setting }
  }

  static func keeperArguments(loginShell: String, cwd: String, command: [String]?) -> [String] {
    let supportedShell = ["/bin/bash", "/bin/zsh"].contains(loginShell) ? loginShell : "/bin/zsh"
    let tail = (command?.isEmpty == false) ? ["--"] + (command ?? []) : []
    return ["--managed-shell", supportedShell, cwd] + tail
  }

  struct KeeperLaunch {
    let sessionDirectory: URL
    let loginShell: String
    let cwd: String
    let command: [String]?
    let environment: [String: String]
  }

  /// Starts a detached `tamok-keeper` process in `launch.sessionDirectory`.
  static func launchKeeperProcess(installation: RostaInstallation, launch: KeeperLaunch) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: installation.keeperExecutable)
    process.currentDirectoryURL = launch.sessionDirectory
    process.arguments = keeperArguments(loginShell: launch.loginShell, cwd: launch.cwd, command: launch.command)
    process.environment = keeperEnvironment(launch.environment)
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
  }

  /// Non-blocking connect-and-close probe: true when nothing listens on `keeper.v1` any more.
  static func isAbandoned(socket path: String) -> Bool {
    var address = sockaddr_un()
    let bytes = path.utf8
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { return false }
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    return connected != 0 && (errno == ECONNREFUSED || errno == ENOENT)
  }

  static func isLive(socket path: String, expectedIdentity: SocketIdentity) -> Bool {
    SocketIdentity(path) == expectedIdentity && !isAbandoned(socket: path)
  }
}

extension LocalWorkspace {
  func startRosta(
    in folder: String,
    rosta: RostaInstallation,
    agent: LocalAgentProgram?,
    script: String?,
    resume: SupaCodeConversation?
  ) -> LocalShell? {
    let shell = LocalShell(id: UUID(), folder: folder, agent: agent?.agent, startedBy: rosta)
    let socketPath = rosta.socketPath(for: shell.name)
    guard socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
      message = "The rosta socket path is too long. Configure a shorter TAMOK_KEEPER_DIRECTORY."
      return nil
    }
    let sessionDirectory: URL
    do {
      sessionDirectory = try LocalRosta.reserveSessionDirectory(named: shell.name, in: rosta.sessionsDirectory)
    } catch {
      message = "Could not prepare the rosta session folder. Check folder permissions."
      return nil
    }
    let command = rostaCommand(agent: agent, script: script, resume: resume)
    var launchEnvironment = environment
    applyTerminalEnvironment(&launchEnvironment, for: folder)
    let launch = LocalRosta.KeeperLaunch(
      sessionDirectory: sessionDirectory, loginShell: loginShell, cwd: folder,
      command: command, environment: launchEnvironment
    )
    guard let keeperProcess = try? LocalRosta.launchKeeperProcess(installation: rosta, launch: launch) else {
      try? FileManager.default.removeItem(at: sessionDirectory)
      message = "Could not start rosta. Check the tamok-keeper installation."
      return nil
    }
    appendSession(shell)
    let view = makeTerminalView(for: shell, show: true)
    awaitRostaSocket(
      shell: shell, view: view, rosta: rosta, sessionDirectory: sessionDirectory, keeperProcess: keeperProcess
    )
    return shell
  }

  private func rostaCommand(
    agent: LocalAgentProgram?, script: String?, resume: SupaCodeConversation?
  ) -> [String]? {
    if let agent {
      return [agent.executable] + StartSettings()
        .arguments(for: agent.agent) + (resume?.resumeArguments ?? agent.agent.briefArguments(""))
    }
    return script.map { [loginShell, "-i", "-c", $0] }
  }

  private func awaitRostaSocket(
    shell: LocalShell, view: LocalTerminal, rosta: RostaInstallation,
    sessionDirectory: URL, keeperProcess: Process
  ) {
    let socketPath = rosta.socketPath(for: shell.name)
    pendingSockets[shell.id] = Task { [weak self, weak view] in
      defer { self?.pendingSockets.removeValue(forKey: shell.id) }
      for attempt in 0 ..< 230 {
        guard let self else { return }
        if let identity = SocketIdentity(socketPath), !LocalRosta.isAbandoned(socket: socketPath),
           let updated = recordSocket(identity, for: shell.id)
        {
          if let view, attachments[shell.id] === view {
            observeTitle(updated)
            startRostaProcess(on: view, shell: updated, rosta: rosta)
          }
          return
        }
        if !keeperProcess.isRunning, SocketIdentity(socketPath) == nil {
          break
        }
        try? await Task.sleep(for: attempt < 30 ? .milliseconds(2) : .milliseconds(15))
      }
      self?.handleRostaStartFailure(shellID: shell.id, view: view, sessionDirectory: sessionDirectory)
    }
  }

  private func handleRostaStartFailure(shellID: UUID, view: LocalTerminal?, sessionDirectory: URL) {
    try? FileManager.default.removeItem(at: sessionDirectory)
    markEnded(shellID)
    if let view, attachments[shellID] === view {
      closeAttachment(shellID)
    }
    if activeID == shellID || displayed.focused == shellID {
      message = "The terminal did not publish its socket. Check folder permissions and the rosta installation."
    }
  }

  func attachRosta(_ shell: LocalShell, show: Bool) {
    guard attachmentChecks[shell.id] == nil else { return }
    guard let rosta = rosta?.serving(shell), let identity = shell.socket else {
      markEnded(shell.id); return
    }
    let socketPath = rosta.socketPath(for: shell.name)
    guard LocalRosta.isLive(socket: socketPath, expectedIdentity: identity) else {
      markEnded(shell.id); return
    }
    closeAttachment(shell.id)
    let focused = displayed.focused == shell.id || show
    guard displayed.visible.contains(shell.id) || focused else { return }
    let view = makeTerminalView(for: shell, show: focused)
    startRostaProcess(on: view, shell: shell, rosta: rosta)
  }
}
