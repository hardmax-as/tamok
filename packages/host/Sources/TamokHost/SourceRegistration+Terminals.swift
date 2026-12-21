import Foundation
import Synchronization

/// A value shared between probes and the sources they make (for example which opt-in adapters are active).
final class SharedValue<Value: Sendable>: Sendable {
  private let storage: Mutex<Value>

  init(_ value: Value) {
    storage = Mutex(value)
  }

  var value: Value {
    storage.withLock { $0 }
  }

  func set(_ value: Value) {
    storage.withLock { $0 = value }
  }
}

/// What the terminal probes share: one runner and one set of agent readers.
struct TerminalProbeContext: Sendable {
  var runner: any CommandRunner
  var claude: ClaudeCodeEnricher
  var codex: CodexEnricher
  var gemini: GeminiEnricher = .init()
  var worktrees: WorktreeResolver
  /// Executables of the active opt-in adapters (kitty, cmux), so their agents are not also hook-only sessions.
  var claimed: SharedValue<Set<String>>

  func claim(_ executable: String, _ active: Bool) {
    var set = claimed.value
    if active {
      set.insert(executable)
    } else {
      set.remove(executable)
    }
    claimed.set(set)
  }
}

extension SourceRegistration {
  /// Zellij, WezTerm, kitty and cmux (TAM-51). Every check only reads: socket files that accept a connection,
  /// `ps`/`lsof` for kitty, and `cmux socket-status`, which reads cmux's settings without connecting. None of
  /// them can start a server or change a setting.
  static func terminalProbes(_ context: TerminalProbeContext) -> [SourceProbe] {
    [
      zellijProbe(context),
      weztermProbe(context),
      kittyProbe(context),
      cmuxProbe(context),
      rexProbe(context),
      paradevProbe(context),
      t3codeProbe(context),
    ]
  }

  /// One socket per session in Zellij's socket directory.
  static func zellijProbe(_ context: TerminalProbeContext) -> SourceProbe {
    let path = ExecutableLocator.find("zellij")
    return SourceProbe(
      id: "zellij",
      name: "Zellij",
      isActive: { path != nil && !UnixSocket.listening(in: ZellijParsers.socketDirectory()).isEmpty },
      make: {
        ZellijSource(
          configuration: .init(zellijPath: path ?? "/usr/bin/false"),
          runner: context.runner, claude: context.claude, codex: context.codex, gemini: context.gemini,
          worktrees: context.worktrees
        )
      }
    )
  }

  /// A running GUI (`gui-sock-<pid>`) or mux server (`sock`) in WezTerm's runtime directory.
  static func weztermProbe(_ context: TerminalProbeContext) -> SourceProbe {
    let path = ExecutableLocator.find("wezterm") ?? existing("/Applications/WezTerm.app/Contents/MacOS/wezterm")
    return SourceProbe(
      id: "wezterm",
      name: "WezTerm",
      isActive: { path != nil && !WezTermParsers.listeningSockets().isEmpty },
      make: {
        WezTermSource(
          configuration: .init(weztermPath: path ?? "/usr/bin/false"),
          runner: context.runner, claude: context.claude, codex: context.codex, gemini: context.gemini,
          worktrees: context.worktrees
        )
      }
    )
  }

  /// A kitty process with a listening remote-control socket. kitty without one needs the user's opt-in.
  static func kittyProbe(_ context: TerminalProbeContext) -> SourceProbe {
    let installed = ExecutableLocator.find("kitty") != nil
      || FileManager.default.fileExists(atPath: "/Applications/kitty.app")
    return SourceProbe(
      id: "kitty",
      check: {
        guard installed else { return .inactive }
        let found = await KittyProtocol.sockets(runner: context.runner)
        context.claim("kitty", !found.sockets.isEmpty)
        if !found.sockets.isEmpty {
          return .active
        }
        return found.kittyRunning ? .needsSetup(KittyProtocol.needsSetup) : .inactive
      },
      make: {
        KittySource(
          configuration: .init(sockets: { await KittyProtocol.sockets(runner: context.runner).sockets }),
          runner: context.runner, claude: context.claude, codex: context.codex, gemini: context.gemini,
          worktrees: context.worktrees
        )
      }
    )
  }

  /// cmux's socket listening in a mode that admits Tamok; in its default mode it needs the user's opt-in.
  static func cmuxProbe(_ context: TerminalProbeContext) -> SourceProbe {
    let path = ExecutableLocator.find("cmux") ?? existing("/Applications/cmux.app/Contents/Resources/bin/cmux")
    let socket = SharedValue<String?>(nil)
    return SourceProbe(
      id: "cmux",
      check: {
        let status = await cmuxStatus(path, runner: context.runner)
        socket.set(status?.socketPath)
        let state: SourceProbe.Status = if let status, UnixSocket.isListening(status.socketPath) {
          status.admitsTamok ? .active : .needsSetup(CmuxProtocol.needsSetup)
        } else {
          .inactive
        }
        context.claim("cmux", state == .active)
        return state
      },
      make: {
        CmuxSource(
          configuration: .init(socket: socket.value ?? "/nonexistent"),
          runner: context.runner, claude: context.claude, codex: context.codex, gemini: context.gemini,
          worktrees: context.worktrees
        )
      }
    )
  }

  /// Superlogical Rex terminal server, active only when `rex` is installed and `rex ls --json` answers.
  static func rexProbe(
    _ context: TerminalProbeContext,
    rexPath: String? = RexCLI.findExecutable()
  ) -> SourceProbe {
    SourceProbe(
      id: "rex",
      name: "Rex",
      isActive: {
        var active = false
        if let rexPath, let result = try? await context.runner.run(RexCLI.listRequest(executable: rexPath)) {
          active = result.status == 0 && !result.truncated
        }
        context.claim("rex-server", active)
        return active
      },
      isInstalled: { rexPath != nil },
      hint: "Start Rex and Tamok picks it up.",
      make: {
        RexSource(
          configuration: .init(rexPath: rexPath),
          runner: context.runner, claude: context.claude, codex: context.codex, gemini: context.gemini,
          worktrees: context.worktrees
        )
      }
    )
  }

  /// Paradev (formerly Superset) local workspace state (`~/.paradev/local.db`), read-only observation.
  /// Resolves `defaultHomeDirectory()` dynamically on each poll unless an explicit resolver override is passed.
  static func paradevProbe(
    _ context: TerminalProbeContext,
    homeDirectory: @escaping @Sendable () -> URL? = { ParadevParsers.defaultHomeDirectory() }
  ) -> SourceProbe {
    SourceProbe(
      id: "paradev",
      name: "Paradev",
      isActive: {
        guard let dir = homeDirectory() else { return false }
        return FileManager.default.fileExists(atPath: dir.appending(path: "local.db").path)
      },
      isInstalled: { homeDirectory() != nil },
      hint: "Open a workspace in Paradev and Tamok picks it up in read-only mode.",
      make: {
        ParadevSource(
          configuration: .init(homeDirectory: homeDirectory()),
          runner: context.runner, claude: context.claude, codex: context.codex, gemini: context.gemini,
          worktrees: context.worktrees
        )
      }
    )
  }

  /// T3 Code local thread state (`~/.t3/userdata/statev2.sqlite` or `state.sqlite`), read-only observation.
  /// Resolves `defaultDataDirectory()` dynamically on each poll unless an explicit resolver override is passed.
  static func t3codeProbe(
    _ context: TerminalProbeContext,
    dataDirectory: @escaping @Sendable () -> URL? = { T3CodeParsers.defaultDataDirectory() }
  ) -> SourceProbe {
    SourceProbe(
      id: "t3code",
      name: "T3 Code",
      isActive: {
        guard let dir = dataDirectory() else { return false }
        return FileManager.default.fileExists(atPath: dir.appending(path: "statev2.sqlite").path)
          || FileManager.default.fileExists(atPath: dir.appending(path: "state.sqlite").path)
      },
      isInstalled: { dataDirectory() != nil },
      hint: "Start a thread in T3 Code and Tamok picks it up in read-only mode.",
      make: {
        T3CodeSource(
          configuration: .init(dataDirectory: dataDirectory()),
          runner: context.runner,
          worktrees: context.worktrees
        )
      }
    )
  }

  /// Hook-only sessions need no server: Claude Code, Codex, Antigravity (`agy`), Pi or Kimi Code being installed is
  /// enough.
  static func plainTerminalProbe(_ context: TerminalProbeContext) -> SourceProbe {
    SourceProbe(
      id: "terminal",
      name: "Plain terminals",
      isActive: {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ClaudeCodeEnricher.Configuration.findClaude() != nil || ExecutableLocator.find("codex") != nil
          || ExecutableLocator.find("agy") != nil
          || StartModelCatalog.findExecutable(.pi) != nil
          || FileManager.default.fileExists(atPath: home.appending(path: ".claude/sessions").path)
          || FileManager.default.fileExists(atPath: home.appending(path: ".codex/sessions").path)
          || FileManager.default.fileExists(atPath: home.appending(path: ".gemini/antigravity-cli/presence").path)
          || PiSessionDirectory.configured()?.exists == true
          || KimiStore.configured().map { FileManager.default.fileExists(atPath: $0.root + "/sessions") } == true
      },
      make: {
        PlainTerminalSource(
          runner: context.runner, claude: context.claude, codex: context.codex, gemini: context.gemini,
          worktrees: context.worktrees, claimed: { context.claimed.value }
        )
      }
    )
  }

  /// `cmux socket-status --json`: the access mode and socket path from cmux's settings, without connecting.
  static func cmuxStatus(_ cmuxPath: String?, runner: any CommandRunner) async -> CmuxSocketStatus? {
    guard let cmuxPath else { return nil }
    let request = CommandRequest(cmuxPath, ["socket-status", "--json"], timeout: .seconds(3), maxOutputBytes: 64 * 1024)
    guard let result = try? await runner.run(request), result.status == 0 else { return nil }
    return CmuxProtocol.status(fromJSON: result.stdout)
  }

  static func keeperProbe(
    _ keeper: HostConfig.KeeperObservation,
    terminalDevices: Set<String>,
    audit: AuditLog?,
    claimed: SharedValue<Set<String>>
  ) -> SourceProbe {
    let directory = KeeperDirectory(path: keeper.directory, extraPaths: keeper.extraDirectories)
    return KeeperSource.probe(
      path: keeper.directory,
      extraPaths: keeper.extraDirectories,
      managedSend: keeper.managedSend,
      managedSize: !keeper.sizeDevices.isEmpty,
      keyboard: !terminalDevices.isEmpty,
      rawKeys: keeper.rawKeys,
      recovery: audit.map { KeeperRecovery(directory: directory, rules: keeper.resumeRules, audit: $0) },
      start: keeper.start,
      identity: KeeperIdentity(
        runner: ProcessCommandRunner(), claude: ClaudeCodeEnricher(runner: ProcessCommandRunner()),
        codex: CodexEnricher(), gemini: GeminiEnricher(), worktrees: WorktreeResolver(runner: ProcessCommandRunner())
      ),
      onActiveChange: { active in
        var set = claimed.value
        if active {
          set.insert("tamok-keeper")
        } else {
          set.remove("tamok-keeper")
        }
        claimed.set(set)
      }
    )
  }

  private static func existing(_ path: String) -> String? {
    FileManager.default.isExecutableFile(atPath: path) ? path : nil
  }
}
