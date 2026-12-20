#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Implements `rosta run`, `rosta wait`, and `rosta write`.
enum RostaRunAndFiles {
  static let maxRunStdinBytes = 256 * 1024
  static let maxWriteFileBytes = 16 * 1024 * 1024

  // MARK: - `rosta run` & `rosta wait`

  static func runCommand(
    session: RostaSession,
    commandArgs: [String],
    detach: Bool,
    forceStdin: Bool,
    io: RostaIO
  ) async throws -> Int32 {
    guard !commandArgs.isEmpty else {
      throw RostaError("run requires a command to execute.")
    }
    let commandText = commandArgs.joined(separator: " ")
    let runID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    let sessionDir = session.sessionDirectory
    let scriptName = "run-\(runID).sh"
    let statusName = "run-\(runID).status"
    let scriptPath = sessionDir + "/" + scriptName
    let statusPath = sessionDir + "/" + statusName
    let statusTmpPath = statusPath + ".tmp"

    try RostaMetadata.writePrivateFile(Data((commandText + "\n").utf8), in: sessionDir, file: scriptName)

    var stdinRedirect = "</dev/null"
    var stdinFileToCleanup: String?
    if forceStdin || !io.isStdinTTY() {
      let piped = try io.readStdin(maxRunStdinBytes)
      if !piped.isEmpty {
        let inName = "run-\(runID).in"
        try RostaMetadata.writePrivateFile(piped, in: sessionDir, file: inName)
        let inPath = sessionDir + "/" + inName
        stdinRedirect = "< \(RostaMetadata.shellSingleQuote(inPath))"
        stdinFileToCleanup = inPath
      }
    }

    let activeRun = RostaMetadata.ActiveRun(
      runId: String(runID),
      statusFile: statusName,
      startedAt: ISO8601DateFormatter().string(from: Date())
    )
    try RostaMetadata.writePrivateJSON(activeRun, in: sessionDir, file: "active-run.json")

    let quotedScript = RostaMetadata.shellSingleQuote(scriptPath)
    let quotedStatusTmp = RostaMetadata.shellSingleQuote(statusTmpPath)
    let quotedStatus = RostaMetadata.shellSingleQuote(statusPath)
    let cleanupTargets = [quotedScript, stdinFileToCleanup.map(RostaMetadata.shellSingleQuote)]
      .compactMap(\.self).joined(separator: " ")
    // Leading space avoids shell history pollution; subshell `( . script )` preserves env/cwd without killing shell.
    let line = " ( . \(quotedScript) ) \(stdinRedirect); __rosta_ec=$?; rm -f \(cleanupTargets); "
      + "printf '%d\\n' \"$__rosta_ec\" > \(quotedStatusTmp) && mv -f \(quotedStatusTmp) \(quotedStatus); "
      + "unset __rosta_ec\r"
    try await session.sendRawBytes(Data(line.utf8))

    if detach {
      return 0
    }
    return try await waitForRun(sessionDir: sessionDir, socketPath: session.endpoint.path, statusFile: statusName)
  }

  static func waitSessions(
    names: [String],
    directory: KeeperDirectory
  ) async throws -> Int32 {
    guard !names.isEmpty else {
      throw RostaError("wait requires at least one session name.")
    }
    var firstFailure: Int32 = 0
    for name in names {
      let sessionDir = RostaMetadata.sessionDirectoryPath(root: directory.path, name: name)
      let socketPath = sessionDir + "/keeper.v1"
      guard let active = RostaMetadata.readPrivateJSON(
        RostaMetadata.ActiveRun.self, in: sessionDir, file: "active-run.json"
      ) else {
        continue
      }
      let code = try await waitForRun(sessionDir: sessionDir, socketPath: socketPath, statusFile: active.statusFile)
      if code != 0, firstFailure == 0 {
        firstFailure = code
      }
    }
    return firstFailure
  }

  private static func waitForRun(sessionDir: String, socketPath: String, statusFile: String) async throws -> Int32 {
    while !Task.isCancelled {
      if let data = RostaMetadata.readPrivateFile(in: sessionDir, file: statusFile, maxBytes: 64),
         let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
         let code = Int32(text)
      {
        RostaMetadata.removePrivateFile(in: sessionDir, file: statusFile)
        RostaMetadata.removePrivateFile(in: sessionDir, file: "active-run.json")
        return code
      }
      if RostaCreate.isAbandonedSocket(socketPath) {
        RostaMetadata.removePrivateFile(in: sessionDir, file: "active-run.json")
        throw RostaError("Session exited while waiting for run to complete.")
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    return 130
  }

  // MARK: - `rosta write`

  /// Writes stdin (capped at 16 MiB) atomically to `filePath` resolved relative to the session's live CWD.
  static func writeFile(session: RostaSession, filePath: String, io: RostaIO) throws {
    guard !filePath.isEmpty, !filePath.utf8.contains(0) else {
      throw RostaError("Invalid destination file path.")
    }
    guard let sessionCwd = session.cwd, !sessionCwd.isEmpty else {
      throw RostaError("Cannot determine working directory for session '\(session.row.id)'.")
    }
    guard let canonicalCwd = RostaCreate.realpathString(sessionCwd) else {
      throw RostaError("Session working directory does not exist: '\(sessionCwd)'.")
    }
    let targetURL = try resolveWriteTarget(filePath: filePath, canonicalCwd: canonicalCwd)
    let payload = try io.readStdin(maxWriteFileBytes)
    try atomicWriteNoFollow(payload, to: targetURL)
  }

  static func resolveWriteTarget(filePath: String, canonicalCwd: String) throws -> URL {
    let baseURL = URL(fileURLWithPath: canonicalCwd, isDirectory: true)
    let candidate: URL
    if filePath.hasPrefix("/") {
      candidate = URL(fileURLWithPath: filePath).standardizedFileURL
    } else {
      let components = filePath.split(separator: "/", omittingEmptySubsequences: true)
      if components.contains("..") {
        let resolved = baseURL.appendingPathComponent(filePath).standardizedFileURL
        let prefix = canonicalCwd.hasSuffix("/") ? canonicalCwd : canonicalCwd + "/"
        guard resolved.path == canonicalCwd || resolved.path.hasPrefix(prefix) else {
          throw RostaError("Relative path escapes session working directory.")
        }
        candidate = resolved
      } else {
        candidate = baseURL.appendingPathComponent(filePath).standardizedFileURL
      }
    }
    let parent = candidate.deletingLastPathComponent()
    let leaf = candidate.lastPathComponent
    guard !leaf.isEmpty, leaf != ".", leaf != ".." else {
      throw RostaError("Destination must name a file, not a directory.")
    }
    guard let canonicalParent = RostaCreate.realpathString(parent.path) else {
      throw RostaError("Destination parent directory does not exist: '\(parent.path)'.")
    }
    if !filePath.hasPrefix("/") {
      let prefix = canonicalCwd.hasSuffix("/") ? canonicalCwd : canonicalCwd + "/"
      guard canonicalParent == canonicalCwd || canonicalParent.hasPrefix(prefix) else {
        throw RostaError("Destination resolves outside session working directory.")
      }
    }
    return URL(fileURLWithPath: canonicalParent, isDirectory: true).appendingPathComponent(leaf)
  }

  private static func atomicWriteNoFollow(_ data: Data, to target: URL) throws {
    let parentPath = target.deletingLastPathComponent().path
    let fileName = target.lastPathComponent
    let dirFD = PlatformC.open(parentPath, O_DIRECTORY | O_RDONLY | O_CLOEXEC)
    guard dirFD >= 0 else { throw RostaError("Cannot open destination directory.") }
    defer { PlatformC.close(dirFD) }

    var existing = stat()
    if fstatat(dirFD, fileName, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
      guard (existing.st_mode & S_IFMT) != S_IFLNK else {
        throw RostaError("Refusing to overwrite symlink '\(fileName)'.")
      }
      guard (existing.st_mode & S_IFMT) == S_IFREG else {
        throw RostaError("Destination is not a regular file.")
      }
    }

    let tempName = ".rosta-write-\(UUID().uuidString.prefix(8)).tmp"
    let fd = openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
    guard fd >= 0 else { throw RostaError("Cannot create temporary file in destination directory.") }
    var committed = false
    defer {
      PlatformC.close(fd)
      if !committed {
        _ = unlinkat(dirFD, tempName, 0)
      }
    }
    try RostaMetadata.writeAll(data, to: fd)
    guard renameat(dirFD, tempName, dirFD, fileName) == 0 else {
      throw RostaError("Cannot move written file into place.")
    }
    committed = true
  }
}
