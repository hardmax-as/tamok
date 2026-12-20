#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Detached session creation (`rosta new` and create-if-missing `rosta attach`).
enum RostaCreate {
  struct Options: Equatable, Sendable {
    let name: String
    let cwd: String?
    let labels: [(key: String, value: String)]
    let shell: String?
    let command: [String]

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.name == rhs.name && lhs.cwd == rhs.cwd && lhs.shell == rhs.shell && lhs.command == rhs.command
        && lhs.labels.count == rhs.labels.count
        && zip(lhs.labels, rhs.labels).allSatisfy { $0.key == $1.key && $0.value == $1.value }
    }
  }

  /// Resolves the Rosta sessions directory for creation (even before `<dataDir>/rosta` exists), canonicalizing
  /// existing parent symlinks (e.g. `/tmp` -> `/private/tmp`) without following a symlink at the target itself.
  static func resolveSessionsDirectory(
    environment: [String: String],
    executable: URL?
  ) throws -> String {
    let raw: String
    if let only = environment["TAMOK_KEEPER_ONLY_DIRECTORY"], !only.isEmpty {
      raw = only
    } else if let explicit = environment["TAMOK_KEEPER_DIRECTORY"], !explicit.isEmpty {
      raw = explicit
    } else if let dataDirectory = try? HostConfig.defaultDataDirectory(
      environment: environment, executable: executable
    ) {
      raw = dataDirectory.appendingPathComponent("rosta", isDirectory: true).path
    } else {
      throw RostaError("Set TAMOK_KEEPER_DIRECTORY to your private rosta session directory.")
    }
    return canonicalParentPath(for: raw)
  }

  static func canonicalParentPath(for path: String) -> String {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    let leaf = url.lastPathComponent
    let parent = url.deletingLastPathComponent()
    guard !leaf.isEmpty, leaf != "/" else { return url.path }
    let resolvedParent: String = if FileManager.default.fileExists(atPath: parent.path),
                                    let canonical = realpathString(parent.path)
    {
      canonical
    } else {
      canonicalParentPath(for: parent.path)
    }
    return URL(fileURLWithPath: resolvedParent, isDirectory: true).appendingPathComponent(leaf).path
  }

  static func realpathString(_ path: String) -> String? {
    guard let resolved = PlatformC.realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  /// Creates `<sessionsDir>` with `0700` without following symlinks on the target component.
  static func ensurePrivateDirectory(_ path: String) throws {
    guard path.hasPrefix("/"), path != "/" else {
      throw RostaError("Invalid sessions directory path.")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    let parent = url.deletingLastPathComponent()
    if !FileManager.default.fileExists(atPath: parent.path) {
      try FileManager.default.createDirectory(
        at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
      )
    }
    var info = stat()
    if lstat(path, &info) == 0 {
      guard (info.st_mode & S_IFMT) != S_IFLNK else {
        throw RostaError("Sessions directory must not be a symlink.")
      }
      guard (info.st_mode & S_IFMT) == S_IFDIR else {
        throw RostaError("Sessions path is not a directory.")
      }
    } else if errno == ENOENT {
      guard mkdir(path, 0o700) == 0 || errno == EEXIST else {
        throw RostaError("Cannot create sessions directory.")
      }
    } else {
      throw RostaError("Cannot inspect sessions directory.")
    }
    let fd = PlatformC.open(path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { throw RostaError("Cannot open private sessions directory.") }
    defer { PlatformC.close(fd) }
    var verified = stat()
    guard PlatformC.fstat(fd, &verified) == 0, verified.st_uid == geteuid() else {
      throw RostaError("Sessions directory must be owned by the current user.")
    }
    if (verified.st_mode & 0o777) != 0o700, fchmod(fd, 0o700) != 0 {
      throw RostaError("Cannot enforce 0700 permissions on sessions directory.")
    }
  }

  static func resolveKeeperExecutable(
    environment: [String: String],
    hostExecutable: URL?
  ) -> String? {
    if let explicit = environment["TAMOK_KEEPER_EXECUTABLE"], !explicit.isEmpty {
      let path = expandTilde(explicit, home: environment["HOME"])
      return isExecutableRegularFile(path) ? path : nil
    }
    var candidates: [String] = []
    if let exe = hostExecutable?.path ?? PlatformProcess.currentExecutablePath() {
      let dir = URL(fileURLWithPath: exe).deletingLastPathComponent()
      candidates.append(dir.appendingPathComponent("tamok-keeper").path)
    }
    if let home = environment["HOME"], !home.isEmpty, home.hasPrefix("/") {
      candidates.append(URL(fileURLWithPath: home).appendingPathComponent(".local/bin/tamok-keeper").path)
    }
    if let found = candidates.first(where: isExecutableRegularFile) {
      return found
    }
    return resolveOnPath("tamok-keeper", pathEnv: environment["PATH"])
  }

  static func resolveCommand(_ command: [String], cwd: String, pathEnv: String?) throws -> [String] {
    guard let program = command.first else { return [] }
    guard !program.isEmpty, !program.utf8.contains(0) else {
      throw RostaError("Command program name cannot be empty.")
    }
    let resolved: String
    if program.hasPrefix("/") {
      guard isExecutableRegularFile(program) else {
        throw RostaError("Command is not executable: '\(program)'.")
      }
      resolved = program
    } else if program.contains("/") {
      let candidate = URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(program).standardizedFileURL
        .path
      guard isExecutableRegularFile(candidate) else {
        throw RostaError("Command is not executable: '\(program)'.")
      }
      resolved = candidate
    } else {
      guard let found = resolveOnPath(program, pathEnv: pathEnv) else {
        throw RostaError("Command not found on PATH: '\(program)'.")
      }
      resolved = found
    }
    guard command.count <= 64 else {
      throw RostaError("Command accepts at most 64 arguments.")
    }
    return [resolved] + Array(command.dropFirst())
  }

  static func resolveOnPath(_ name: String, pathEnv: String?) -> String? {
    let entries = (pathEnv ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
    for dir in entries where !dir.isEmpty {
      let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name).path
      if isExecutableRegularFile(candidate) {
        return candidate
      }
    }
    return nil
  }

  static func isExecutableRegularFile(_ path: String) -> Bool {
    guard path.hasPrefix("/") else { return false }
    var info = stat()
    guard stat(path, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFREG,
          access(path, X_OK) == 0
    else { return false }
    return true
  }

  private static func expandTilde(_ path: String, home: String?) -> String {
    guard path.hasPrefix("~/"), let home, !home.isEmpty else { return path }
    return home + String(path.dropFirst())
  }
}

extension RostaCreate {
  /// Creates and starts a detached Rosta session, waiting up to 3s for `keeper.v1` to accept connections.
  static func createSession(
    options: Options,
    sessionsDirectory: String,
    environment: [String: String],
    hostExecutable: URL?
  ) async throws {
    guard RostaMetadata.isValidSessionName(options.name) else {
      throw RostaError("Invalid session name '\(options.name)'.")
    }
    guard RostaMetadata.fitsUnixSocketPath(sessionsDirectory: sessionsDirectory, name: options.name) else {
      throw RostaError("Session socket path is too long for Unix domain sockets.")
    }
    try ensurePrivateDirectory(sessionsDirectory)
    guard let keeperPath = resolveKeeperExecutable(environment: environment, hostExecutable: hostExecutable) else {
      throw RostaError("Cannot locate tamok-keeper. Set TAMOK_KEEPER_EXECUTABLE or install ~/.local/bin/tamok-keeper.")
    }
    let cwd = try resolveWorkingDirectory(options.cwd)
    let shell = try resolveShell(options.shell, environment: environment)
    let command = try resolveCommand(options.command, cwd: cwd, pathEnv: environment["PATH"])
    let sessionDir = try reserveSessionDirectory(name: options.name, in: sessionsDirectory)
    let launch = LaunchSpec(
      keeperPath: keeperPath, sessionDir: sessionDir, sessionsDirectory: sessionsDirectory,
      options: options, cwd: cwd, shell: shell, command: command, environment: environment
    )
    do {
      try writeInitialMetadata(launch)
      try await launchAndAwaitKeeper(launch)
    } catch {
      cleanupSessionDirectory(sessionDir)
      throw error
    }
  }

  private struct LaunchSpec {
    let keeperPath: String
    let sessionDir: String
    let sessionsDirectory: String
    let options: Options
    let cwd: String
    let shell: String
    let command: [String]
    let environment: [String: String]
  }

  private static func resolveWorkingDirectory(_ requested: String?) throws -> String {
    let raw = requested ?? FileManager.default.currentDirectoryPath
    guard let canonical = realpathString(raw) else {
      throw RostaError("Working directory does not exist: '\(raw)'.")
    }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue else {
      throw RostaError("Working directory is not a directory: '\(raw)'.")
    }
    return canonical
  }

  private static func resolveShell(_ explicit: String?, environment: [String: String]) throws -> String {
    if let explicit {
      guard ["/bin/zsh", "/bin/bash"].contains(explicit), isExecutableRegularFile(explicit) else {
        throw RostaError("Shell must be an executable /bin/zsh or /bin/bash.")
      }
      return explicit
    }
    for candidate in [environment["TAMOK_KEEPER_SHELL"], environment["SHELL"], "/bin/zsh", "/bin/bash"]
      .compactMap(\.self)
    {
      if ["/bin/zsh", "/bin/bash"].contains(candidate), isExecutableRegularFile(candidate) {
        return candidate
      }
    }
    throw RostaError("Neither /bin/zsh nor /bin/bash is available.")
  }

  private static func reserveSessionDirectory(name: String, in sessionsDirectory: String) throws -> String {
    let sessionDir = RostaMetadata.sessionDirectoryPath(root: sessionsDirectory, name: name)
    var info = stat()
    if lstat(sessionDir, &info) == 0 {
      guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid(), (info.st_mode & 0o777) == 0o700 else {
        throw RostaError("Session path '\(name)' already exists with invalid type or permissions.")
      }
      let socketPath = sessionDir + "/keeper.v1"
      if !isAbandonedSocket(socketPath) {
        throw RostaError("Session '\(name)' already exists.")
      }
      cleanupSessionDirectory(sessionDir)
    }
    guard mkdir(sessionDir, 0o700) == 0 else {
      throw RostaError("Session '\(name)' already exists or could not be created.")
    }
    let fd = PlatformC.open(sessionDir, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else {
      rmdir(sessionDir)
      throw RostaError("Cannot verify created session directory.")
    }
    defer { PlatformC.close(fd) }
    var verified = stat()
    guard PlatformC.fstat(fd, &verified) == 0, verified.st_uid == geteuid(), (verified.st_mode & 0o777) == 0o700 else {
      rmdir(sessionDir)
      throw RostaError("Created session directory failed permission check.")
    }
    return sessionDir
  }

  static func isAbandonedSocket(_ path: String) -> Bool {
    var info = stat()
    if lstat(path, &info) != 0 {
      return errno == ENOENT
    }
    let fd = PlatformC.socket(AF_UNIX, PlatformSocket.stream, 0)
    guard fd >= 0 else { return false }
    defer { PlatformC.close(fd) }
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return false }
    let rc = PlatformSocket.connectUnix(fd, path: path)
    if rc == 0 {
      return false
    }
    return errno == ECONNREFUSED || errno == ENOENT
  }

  private static func writeInitialMetadata(_ launch: LaunchSpec) throws {
    if !launch.options.labels.isEmpty {
      let labels = try RostaMetadata.applyLabels(launch.options.labels, to: [:])
      try RostaMetadata.saveLabels(labels, in: launch.sessionDir)
    }
    let meta = RostaMetadata.SessionMeta(
      cwd: launch.cwd,
      shell: launch.shell,
      createdAt: ISO8601DateFormatter().string(from: Date()),
      command: launch.command.first.map { URL(fileURLWithPath: $0).lastPathComponent }
    )
    try RostaMetadata.writePrivateJSON(meta, in: launch.sessionDir, file: "meta.json")
    RostaMetadata.recordTrackedEnvironment(
      in: launch.sessionDir,
      sessionName: launch.options.name,
      sessionsDirectory: launch.sessionsDirectory,
      cwd: launch.cwd,
      callerEnvironment: launch.environment
    )
  }

  private static func launchAndAwaitKeeper(_ launch: LaunchSpec) async throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: launch.keeperPath)
    process.currentDirectoryURL = URL(fileURLWithPath: launch.sessionDir, isDirectory: true)
    process.arguments = launch.command.isEmpty
      ? ["--managed-shell", launch.shell, launch.cwd]
      : ["--managed-shell", launch.shell, launch.cwd, "--"] + launch.command
    process.environment = KeeperStart.keeperEnvironment(launch.environment)
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let readyPipe = Pipe()
    process.standardOutput = readyPipe
    try process.run()
    let socketPath = launch.sessionDir + "/keeper.v1"
    let deadline = ContinuousClock.now + .seconds(3)
    let readyFD = readyPipe.fileHandleForReading.fileDescriptor
    _ = fcntl(readyFD, F_SETFL, O_NONBLOCK)
    var sawReadyByte = false
    while ContinuousClock.now < deadline {
      if !sawReadyByte {
        var byte: UInt8 = 0
        if PlatformC.read(readyFD, &byte, 1) == 1, byte == 1 {
          sawReadyByte = true
        }
      }
      if !isAbandonedSocket(socketPath) {
        return
      }
      if !process.isRunning {
        throw RostaError("tamok-keeper exited before publishing its socket.")
      }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw RostaError("Timed out waiting for rosta session socket.")
  }
}

extension RostaCreate {
  /// Removes known stale Rosta files inside a private session directory and rmdirs it if empty.
  static func cleanupSessionDirectory(_ sessionDir: String) {
    let dirFD = RostaMetadata.openPrivateSessionDir(sessionDir)
    guard dirFD >= 0 else { return }
    let known = [
      "keeper.v1", "history.v1", "resume.sock", "resume.v1", "resume.stable", "resume.automatic", "resume.tap",
      "labels.json", "meta.json", "env.json", "active-run.json",
    ]
    for file in known {
      _ = unlinkat(dirFD, file, 0)
    }
    if let dupFD = dup(dirFD) as Int32?, dupFD >= 0, let dir = fdopendir(dupFD) {
      defer { closedir(dir) }
      while let entry = readdir(dir) {
        guard let name = PlatformDirent.name(entry) else { continue }
        if name.hasPrefix("run-") || name.hasPrefix(".resume.") || name.hasPrefix(".labels.")
          || name.hasPrefix(".meta.") || name.hasPrefix(".env.") || name.hasPrefix(".active-run.")
        {
          _ = unlinkat(dirFD, name, 0)
        }
      }
    }
    PlatformC.close(dirFD)
    _ = rmdir(sessionDir)
  }
}
