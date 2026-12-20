#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol
#if canImport(Security)
  import Security
#endif

/// Injectable standard I/O channels so tests can capture stdout/stderr and feed stdin deterministically.
struct RostaIO: Sendable {
  let readStdin: @Sendable (Int) throws -> Data
  let writeStdout: @Sendable (Data) throws -> Void
  let writeStderr: @Sendable (String) -> Void
  let isStdinTTY: @Sendable () -> Bool

  static let standard = Self(
    readStdin: { maxBytes in try Self.readDescriptor(STDIN_FILENO, maxBytes: maxBytes) },
    writeStdout: { data in try FileHandle.standardOutput.write(contentsOf: data) },
    writeStderr: { message in TamokCommandLine.printError(message) },
    isStdinTTY: { isatty(STDIN_FILENO) == 1 }
  )

  func writeLine(_ line: String) throws {
    try writeStdout(Data((line + "\n").utf8))
  }

  private static func readDescriptor(_ fd: Int32, maxBytes: Int) throws -> Data {
    var out = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let n = PlatformC.read(fd, &buffer, buffer.count)
      if n > 0 {
        guard out.count + n <= maxBytes else {
          throw RostaError("Standard input exceeds \(maxBytes)-byte limit.")
        }
        out.append(buffer, count: n)
      } else if n == 0 {
        return out
      } else if errno == EINTR {
        continue
      } else {
        throw RostaError("Failed reading from standard input.")
      }
    }
  }
}

/// The rosta entry point runs inside the project-signed host image. It opens local keeper sockets directly.
public enum RostaCommandLine {
  static let maxScanSessions = KeeperDirectory.defaultMaxEndpoints
  static let maxSendBytes = 256 * 1024
  static let maxPrintBytes = 16 * 1024

  static let usage = """
  usage: rosta <command> [options] [args...]
         tamok-host rosta <command> [options] [args...]

  Commands:
    ls | list | l [--short] [--json]               List live sessions
    new <name> [--cwd <dir>] [--labels "k=v ..."] [--shell /bin/zsh|/bin/bash] [--] [cmd...]
                                                   Create a detached session
    attach | a <name> [--cwd <dir>] [--labels ...] [--shell ...] [--] [cmd...]
                                                   Attach to session (creates if missing; Ctrl-] detaches)
    history | hi <name> [--screen] [--scrollback N] [--vt | --html]
                                                   Read session history or visible screen
    send | s <name> [text...]                      Send raw bytes (stdin if no text; no automatic Return)
    run | r <name> [-d|--detach] [--stdin] <cmd...>
                                                   Run command in session and propagate exit code
    wait | w <name>...                             Wait for detached runs to complete
    tail | t <name>...                             Follow live session output read-only
    print | p <name> [text...]                     Inject display-only text without PTY stdin
    write | wr <name> <file_path>                  Write stdin atomically relative to session cwd
    detach | d <name>                              Release active local controller
    kill | k <name>... [--force]                   Terminate session(s) and clean up
    get <name> [key]                               Read session labels
    set <name> k=v...                              Set/unset session labels (k= unsets)
    clear <name>                                   Remove all session labels
    print-env [-s|--shell] <name> [key]            Print tracked session environment
    split [--horizontal|--vertical] [--save <n>] <s1> <s2>... | --layout <name>
                                                   Attach multiple sessions in split panes (Ctrl-] Tab/d)
    layout save|restore|ls|show|rm ...             Save and restore pane layouts across restarts
    completions | c <bash|zsh|fish>                Emit shell completion script
    version | v                                    Print version and resolved paths
    help | -h | --help                             Show this help
  """

  /// Resolves the Rosta session directory from explicit overrides or `<dataDir>/rosta` when it exists.
  static func resolveDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    executable: URL? = Bundle.main.executableURL
  ) -> String? {
    if let only = environment["TAMOK_KEEPER_ONLY_DIRECTORY"], !only.isEmpty {
      return only
    }
    if let explicit = environment["TAMOK_KEEPER_DIRECTORY"], !explicit.isEmpty {
      return explicit
    }
    guard let dataDirectory = try? HostConfig.defaultDataDirectory(environment: environment, executable: executable)
    else { return nil }
    let defaultDirectory = dataDirectory.appendingPathComponent("rosta", isDirectory: true)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: defaultDirectory.path, isDirectory: &isDirectory),
          isDirectory.boolValue
    else { return nil }
    return defaultDirectory.path
  }

  public static func run(
    _ arguments: [String],
    environment: [String: String] = ProcessInfo.processInfo.environment,
    executable: URL? = Bundle.main.executableURL
  ) async -> Int32 {
    await run(arguments, environment: environment, executable: executable, io: .standard)
  }

  static func run(
    _ arguments: [String],
    environment: [String: String] = ProcessInfo.processInfo.environment,
    executable: URL? = Bundle.main.executableURL,
    io: RostaIO
  ) async -> Int32 {
    let command: ParsedCommand
    do {
      command = try parse(arguments)
    } catch let error as UsageError {
      io.writeStderr(error.message.isEmpty ? usage : "rosta: \(error.message)\n\n\(usage)")
      return 64
    } catch {
      io.writeStderr("rosta: \(error)")
      return 1
    }
    do {
      return try await dispatch(command, environment: environment, executable: executable, io: io)
    } catch {
      io.writeStderr("rosta: \(error)")
      return 1
    }
  }

  private struct Context {
    let environment: [String: String]
    let executable: URL?
    let io: RostaIO
  }

  private static func dispatch(
    _ command: ParsedCommand,
    environment: [String: String],
    executable: URL?,
    io: RostaIO
  ) async throws -> Int32 {
    let ctx = Context(environment: environment, executable: executable, io: io)
    switch command {
    case .help:
      try io.writeLine(usage)
      return 0
    case .version:
      try emitVersion(ctx)
      return 0
    case let .completions(shell):
      try io.writeLine(RostaCompletions.script(for: shell))
      return 0
    case let .list(short, json):
      try await runList(short: short, json: json, ctx: ctx)
      return 0
    case let .new(options):
      let dir = try RostaCreate.resolveSessionsDirectory(environment: environment, executable: executable)
      try await RostaCreate.createSession(
        options: options, sessionsDirectory: dir, environment: environment, hostExecutable: executable
      )
      try io.writeLine(options.name)
      return 0
    case let .attach(options):
      try await runAttach(options: options, ctx: ctx)
      return 0
    case .history, .send, .runCmd, .wait, .tail, .displayPrint, .write, .detach, .kill:
      return try await dispatchSessionAction(command, ctx: ctx)
    case .getLabel, .setLabels, .clearLabels, .printEnv:
      return try await dispatchMetadataAction(command, ctx: ctx)
    case let .layout(subcommand):
      return try await RostaLayoutCommands.runLayout(
        subcommand,
        environment: environment,
        executable: executable,
        io: io
      )
    case let .split(options):
      return try await RostaLayoutCommands.runSplit(options, environment: environment, executable: executable, io: io)
    }
  }
}

extension RostaCommandLine {
  private static func dispatchSessionAction(_ command: ParsedCommand, ctx: Context) async throws -> Int32 {
    let (directory, endpoints) = try scanExisting(ctx)
    switch command {
    case let .history(rawName, options):
      try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
        .history(options: options, io: ctx.io)
      return 0
    case let .send(rawName, textArgs):
      let session = try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
      try await session.sendRawBytes(inputBytes(textArgs: textArgs, maxBytes: maxSendBytes, io: ctx.io))
      return 0
    case let .runCmd(rawName, detach, forceStdin, cmdArgs):
      let session = try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
      return try await RostaRunAndFiles.runCommand(
        session: session, commandArgs: cmdArgs, detach: detach, forceStdin: forceStdin, io: ctx.io
      )
    case let .wait(rawNames):
      let names = try rawNames.map { try RostaMetadata.resolveSessionName($0, environment: ctx.environment) }
      return try await RostaRunAndFiles.waitSessions(names: names, directory: directory)
    default:
      return try await dispatchStreamOrControl(command, directory: directory, endpoints: endpoints, ctx: ctx)
    }
  }

  private static func dispatchStreamOrControl(
    _ command: ParsedCommand,
    directory: KeeperDirectory,
    endpoints: [String: KeeperDirectory.Endpoint],
    ctx: Context
  ) async throws -> Int32 {
    switch command {
    case let .tail(rawNames):
      var sessions: [RostaSession] = []
      for raw in rawNames {
        try await sessions.append(openRequired(raw, in: endpoints, directory: directory, ctx: ctx))
      }
      try await RostaSession.tail(sessions: sessions, io: ctx.io)
    case let .displayPrint(rawName, textArgs):
      let session = try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
      try await session.displayPrint(inputBytes(textArgs: textArgs, maxBytes: maxPrintBytes, io: ctx.io))
    case let .write(rawName, filePath):
      let session = try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
      try RostaRunAndFiles.writeFile(session: session, filePath: filePath, io: ctx.io)
    case let .detach(rawName):
      try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx).detachController()
    case let .kill(rawNames, force):
      for raw in rawNames {
        try await openRequired(raw, in: endpoints, directory: directory, ctx: ctx).terminate(force: force)
      }
    default:
      break
    }
    return 0
  }

  private static func dispatchMetadataAction(_ command: ParsedCommand, ctx: Context) async throws -> Int32 {
    let (directory, endpoints) = try scanExisting(ctx)
    switch command {
    case let .getLabel(rawName, key):
      let session = try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
      return try emitLabels(session.labels, key: key, io: ctx.io)
    case let .setLabels(rawName, pairs):
      let session = try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
      let updated = try RostaMetadata.applyLabels(RostaMetadata.parseLabelAssignments(pairs), to: session.labels)
      try RostaMetadata.saveLabels(updated, in: session.sessionDirectory)
      return 0
    case let .clearLabels(rawName):
      let session = try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
      try RostaMetadata.saveLabels([:], in: session.sessionDirectory)
      return 0
    case let .printEnv(rawName, key, shellQuote):
      let session = try await openRequired(rawName, in: endpoints, directory: directory, ctx: ctx)
      let env = RostaMetadata.loadTrackedEnvironment(
        in: session.sessionDirectory, sessionName: session.row.id,
        sessionsDirectory: directory.path, liveCwd: session.cwd
      )
      return try emitEnvironment(env, key: key, shellQuote: shellQuote, io: ctx.io)
    default:
      return 0
    }
  }

  private static func emitLabels(_ labels: [String: String], key: String?, io: RostaIO) throws -> Int32 {
    if let key {
      try RostaMetadata.validateLabelKey(key)
      guard let value = labels[key] else { return 1 }
      try io.writeLine(value)
      return 0
    }
    for k in labels.keys.sorted() {
      try io.writeLine("\(k)=\(labels[k] ?? "")")
    }
    return 0
  }

  private static func emitEnvironment(_ env: [String: String], key: String?, shellQuote: Bool, io: RostaIO) throws
    -> Int32
  {
    if let key {
      guard let value = env[key] else { return 1 }
      try io.writeLine(shellQuote ? "export \(key)=\(RostaMetadata.shellSingleQuote(value))" : value)
      return 0
    }
    for k in env.keys.sorted() {
      let val = env[k] ?? ""
      try io.writeLine(shellQuote ? "export \(k)=\(RostaMetadata.shellSingleQuote(val))" : "\(k)=\(val)")
    }
    return 0
  }

  private static func runList(short: Bool, json: Bool, ctx: Context) async throws {
    let (directory, endpoints) = try scanExisting(ctx)
    let rows = await RostaSession.listAll(endpoints, directory: directory)
    if json {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try ctx.io.writeStdout(encoder.encode(rows.map { $0.listEntry() }) + Data("\n".utf8))
      return
    }
    if short {
      for session in rows {
        try ctx.io.writeLine(session.row.id)
      }
      return
    }
    let hasLabels = rows.contains { !$0.labels.isEmpty }
    try ctx.io.writeLine(hasLabels ? "SESSION\tTITLE\tAGENT\tSTATE\tLABELS" : "SESSION\tTITLE\tAGENT\tSTATE")
    for session in rows {
      let r = session.row
      let suffix = hasLabels ? "\t\(RostaMetadata.formatLabelsInline(session.labels))" : ""
      try ctx.io.writeLine("\(r.id)\t\(r.title)\t\(r.agent)\t\(session.state)\(suffix)")
    }
  }

  private static func runAttach(options: RostaCreate.Options, ctx: Context) async throws {
    let name = try RostaMetadata.resolveSessionName(options.name, environment: ctx.environment)
    let dirPath = try RostaCreate.resolveSessionsDirectory(environment: ctx.environment, executable: ctx.executable)
    let directory = KeeperDirectory(path: dirPath)
    if let endpoints = directory.scan(maxEndpoints: maxScanSessions),
       let endpoint = endpoints[name],
       let existing = await RostaSession.open(endpoint, name: name, directory: directory)
    {
      try await existing.attach()
      return
    }
    let resolved = RostaCreate.Options(
      name: name, cwd: options.cwd, labels: options.labels, shell: options.shell, command: options.command
    )
    try await RostaCreate.createSession(
      options: resolved, sessionsDirectory: dirPath, environment: ctx.environment, hostExecutable: ctx.executable
    )
    guard let endpoints = directory.scan(maxEndpoints: maxScanSessions),
          let endpoint = endpoints[name],
          let created = await RostaSession.open(endpoint, name: name, directory: directory)
    else { throw RostaError("Created session is unavailable.") }
    try await created.attach()
  }

  private static func emitVersion(_ ctx: Context) throws {
    let keeper = RostaCreate.resolveKeeperExecutable(environment: ctx.environment, hostExecutable: ctx.executable)
      ?? "(not found)"
    let sessionsDir = (try? RostaCreate.resolveSessionsDirectory(
      environment: ctx.environment, executable: ctx.executable
    )) ?? "(not configured)"
    try ctx.io.writeLine("rosta \(HostInfo.version) (protocol v\(HostInfo.protocolVersion))")
    try ctx.io.writeLine("keeper\t\(keeper)")
    try ctx.io.writeLine("sessions_dir\t\(sessionsDir)")
  }

  private static func scanExisting(_ ctx: Context) throws -> (KeeperDirectory, [String: KeeperDirectory.Endpoint]) {
    guard let path = resolveDirectory(environment: ctx.environment, executable: ctx.executable) else {
      throw RostaError("Set TAMOK_KEEPER_DIRECTORY to your private rosta session directory.")
    }
    let directory = KeeperDirectory(path: path)
    guard let endpoints = directory.scan(maxEndpoints: maxScanSessions) else {
      throw RostaError("Cannot scan the private rosta session directory.")
    }
    return (directory, endpoints)
  }

  private static func openRequired(
    _ rawName: String,
    in endpoints: [String: KeeperDirectory.Endpoint],
    directory: KeeperDirectory,
    ctx: Context
  ) async throws -> RostaSession {
    let name = try RostaMetadata.resolveSessionName(rawName, environment: ctx.environment)
    guard let endpoint = endpoints[name],
          let session = await RostaSession.open(endpoint, name: name, directory: directory)
    else { throw RostaError("Session '\(name)' is unavailable.") }
    return session
  }

  private static func inputBytes(textArgs: [String], maxBytes: Int, io: RostaIO) throws -> Data {
    if !textArgs.isEmpty {
      let data = Data(textArgs.joined(separator: " ").utf8)
      guard data.count <= maxBytes else { throw RostaError("Input exceeds \(maxBytes)-byte limit.") }
      return data
    }
    return try io.readStdin(maxBytes)
  }
}
