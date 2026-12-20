import Darwin
import Foundation
import TamokProtocol

/// Finder launches do not inherit the user's interactive shell PATH.
nonisolated enum LocalZmx {
  static let installHint = "Install zmx \(ZmxInstallation.supportedVersions) in ~/.local/bin, /opt/homebrew/bin "
    + "or /usr/local/bin, then choose Refresh."

  /// The first supported installation: new terminals start there.
  static func resolve(home: URL, environment: [String: String], candidates: [String]? = nil) -> ZmxInstallation? {
    installations(home: home, environment: environment, candidates: candidates, first: true).first
  }

  /// `installations`, off the main actor: each probe starts a process.
  @concurrent static func resolveAll(
    home: URL, environment: [String: String], candidates: [String]?
  ) async -> [ZmxInstallation] {
    installations(home: home, environment: environment, candidates: candidates)
  }

  /// The installation whose socket directory holds the shell's daemon. The one that started it decides, because
  /// two installations can share a directory and only its CLI speaks that daemon's protocol. That CLI must still
  /// speak the saved protocol: zmx upgraded in place keeps its path while the old daemon runs on. A tab saved
  /// without an executable was started by 0.8.1. The saved socket identity rejects a replacement.
  @MainActor static func installation(for shell: LocalShell, among installations: [ZmxInstallation])
    -> ZmxInstallation?
  {
    guard let identity = shell.socket else { return nil }
    let started = shell.zmx.map { path in
      installations.filter { $0.executable == path && shell.zmxProtocol == ZmxProtocol($0.abi) }
    } ?? installations.filter { $0.abi == .packed081 }
    return started.first { SocketIdentity($0.directory.appending(path: shell.name).path) == identity }
  }

  /// Pin the saved daemon before passing its name to the create-or-attach CLI.
  static func pin(_ name: String, in directory: URL, identity: SocketIdentity) throws -> URL? {
    let alias = directory.appending(path: ".t-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(
      at: alias,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    let link = alias.appending(path: "t")
    guard Darwin.link(directory.appending(path: name).path, link.path) == 0,
          SocketIdentity(link.path) == identity, !isAbandoned(socket: link.path)
    else {
      try? FileManager.default.removeItem(at: alias)
      return nil
    }
    return alias
  }

  /// Read the current CLI version and require its Info exchange with the saved daemon to succeed before attach.
  @concurrent static func canAttach(
    _ installation: ZmxInstallation, in alias: URL, named name: String, environment: [String: String]
  ) async -> Bool {
    guard let version = LocalCommand.read(installation.executable, ["version"], environment: environment),
          let output = String(data: version, encoding: .utf8),
          ZmxInstallation(executable: installation.executable, versionOutput: output) == installation
    else { return false }
    var env = environment
    env["ZMX_DIR"] = alias.path
    return LocalTitleProcess.listedChild(named: name, executable: installation.executable, environment: env) != nil
  }

  /// Every supported installation, in the candidates' order. A tab keeps the one that started its daemon, so
  /// installing zmx 1.x in front of 0.8.1 leaves 0.8.1's tabs reachable.
  static func installations(
    home: URL, environment: [String: String], candidates: [String]? = nil, first: Bool = false
  ) -> [ZmxInstallation] {
    var found: [ZmxInstallation] = []
    for path in candidates ?? ZmxInstallation.candidates(home: home) {
      guard FileManager.default.isExecutableFile(atPath: path),
            let data = LocalCommand.read(path, ["version"], environment: environment),
            let version = String(bytes: data, encoding: .utf8),
            let installation = ZmxInstallation(executable: path, versionOutput: version)
      else { continue }
      found.append(installation)
      if first {
        break
      }
    }
    return found
  }

  /// True when nothing listens on a daemon's socket any more: the daemon was killed, or the Mac restarted, and
  /// only the file is left. zmx's create-or-attach CLI would start a new session in its place. The probe only
  /// connects and closes, as `zmx ls` and the host's reads do; a socket that cannot be checked counts as live.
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
    return connected != 0 && errno == ECONNREFUSED
  }
}

extension LocalWorkspace {
  func installation(for shell: LocalShell) -> ZmxInstallation? {
    LocalZmx.installation(for: shell, among: installations)
  }

  func startZmx(
    in folder: String,
    backend: ZmxInstallation,
    agent: LocalAgentProgram?,
    script: String?,
    resume: SupaCodeConversation?
  ) -> LocalShell? {
    let directory = backend.directory
    let shell = LocalShell(id: UUID(), folder: folder, agent: agent?.agent, startedBy: backend)
    let socket = directory.appending(path: shell.name)
    guard socket.path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
      message = "The zmx socket path is too long. Configure a shorter ZMX_DIR for the host and the workspace."
      return nil
    }
    guard !FileManager.default.fileExists(atPath: socket.path) else {
      message = "This terminal name is already in use. Choose New Terminal again."
      return nil
    }
    appendSession(shell)
    let args = agent.map {
      [$0.executable] + StartSettings()
        .arguments(for: $0.agent) + (resume?.resumeArguments ?? $0.agent.briefArguments(""))
    } ?? [loginShell, "-l"] + (script.map { ["-i", "-c", $0] } ?? [])
    launch(shell, executable: backend.executable, args: args, cwd: folder, directory: directory)
    pendingSockets[shell.id] = Task { [weak self] in
      defer { self?.pendingSockets.removeValue(forKey: shell.id) }
      for _ in 0 ..< 100 {
        guard let self else { return }
        if let identity = SocketIdentity(socket.path), let updated = recordSocket(identity, for: shell.id) {
          observeTitle(updated)
          return
        }
        try? await Task.sleep(for: .milliseconds(30))
      }
      if self?.activeID == shell.id {
        self?.message = "The terminal did not publish its socket. Check folder permissions and the zmx installation."
      }
    }
    return shell
  }

  func attachZmx(_ shell: LocalShell, show: Bool) {
    guard attachmentChecks[shell.id] == nil else { return }
    guard let identity = shell.socket, let installation = installation(for: shell) else {
      markEnded(shell.id); return
    }
    let alias: URL
    do {
      guard let pin = try LocalZmx.pin(shell.name, in: installation.directory, identity: identity) else {
        markEnded(shell.id); return
      }
      alias = pin
    } catch {
      waitingForResume.insert(shell.id)
      message = "Could not attach. Check write access to the zmx socket directory."
      return
    }
    closeAttachment(shell.id)
    aliases[shell.id] = alias
    let previousFocus = displayed.focused
    attachmentChecks[shell.id] = Task {
      let compatible = await LocalZmx.canAttach(installation, in: alias, named: shell.name, environment: environment)
      guard !Task.isCancelled, aliases[shell.id] == alias else { return }
      attachmentChecks[shell.id] = nil
      guard compatible, SocketIdentity(alias.appending(path: "t").path) == identity else {
        closeAttachment(shell.id)
        waitingForResume.insert(shell.id)
        message = "Could not verify the terminal protocol. Refresh before resuming."
        return
      }
      let focused = displayed.focused == shell.id || (show && displayed.focused == previousFocus)
      guard displayed.visible.contains(shell.id) || focused else { closeAttachment(shell.id); return }
      launch(
        shell, executable: installation.executable, args: ["/usr/bin/false"], cwd: "/",
        directory: alias, name: "t", show: focused
      )
    }
  }

  /// `show` makes the new viewer the input target: a new terminal, or Resume Terminal.
  func launch(
    _ shell: LocalShell, executable: String, args: [String], cwd: String, directory: URL,
    name: String? = nil, show: Bool = true
  ) {
    var env = environment
    if shell.agent != nil {
      env["PATH"] = agentDirectories.joined(separator: ":")
    }
    env["TERM"] = "xterm-256color"
    env["COLORTERM"] = "truecolor"
    env["COLORFGBG"] = TerminalThemePalette.palette(for: terminalBackdrop).colorFGBG
    env["ZMX_DIR"] = directory.path
    applyTerminalEnvironment(&env, for: shell.folder)
    let view = makeTerminalView(for: shell, show: show)
    // `--labels` on attach rewrites an existing session's labels, so a SupaCode session keeps its own (TAM-225).
    let labels = shell.supaCodeSession == nil ? ["--labels", "title=" + (shell.agent?.rawValue ?? "Terminal")] : []
    view.startProcess(
      executable: "/usr/bin/env",
      args: ["-C", cwd, executable, "attach"] + labels + [name ?? shell.name] + args,
      environment: env.map { "\($0.key)=\($0.value)" },
      currentDirectory: "/"
    )
  }

  func agentUnavailable(_ shell: LocalShell) -> Bool {
    guard shell.agent != nil else { return false }
    if shell.effectiveBackend == .rosta {
      guard rosta != nil else { return false }
      if isStarting(shell.id) {
        return false
      }
      return hasEnded(shell) || (shell.socket == nil && attachment(for: shell.id) == nil)
    }
    guard backend != nil else { return false }
    return hasEnded(shell) || installation(for: shell) == nil
  }
}
