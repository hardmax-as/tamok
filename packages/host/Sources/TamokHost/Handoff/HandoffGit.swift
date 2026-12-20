#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Errors thrown by `HandoffExporter` and `HandoffImporter`.
public enum SessionHandoffError: Error, Equatable, Sendable {
  case validation(String)
  case payloadTooLarge(String)
  case notFound(String)
  case refused(String)
  case conflict(String)
  case gitFailed(String)

  public var message: String {
    switch self {
    case let .validation(detail),
         let .payloadTooLarge(detail),
         let .notFound(detail),
         let .refused(detail),
         let .conflict(detail),
         let .gitFailed(detail):
      detail
    }
  }

  public var auditCode: String {
    switch self {
    case .validation: "validation_failed"
    case .payloadTooLarge: WireErrorCode.tooLarge.rawValue
    case .notFound: WireErrorCode.unknownSession.rawValue
    case .refused: WireErrorCode.refused.rawValue
    case .conflict: "conflict"
    case .gitFailed: WireErrorCode.adapterFailed.rawValue
    }
  }
}

/// Safe, cross-platform Git subprocess and filesystem helpers for session handoff.
enum HandoffGit {
  static let readTimeout: Duration = .seconds(15)
  static let bundleTimeout: Duration = .seconds(30)
  static let writeTimeout: Duration = .seconds(30)

  static let safetyFlags: [String] = [
    "-c", "core.fsmonitor=false",
    "-c", "core.hooksPath=/dev/null",
    "-c", "core.quotepath=false",
    "-c", "color.ui=false",
    "-c", "protocol.file.allow=never",
  ]

  static func defaultGitExecutable() -> String {
    let candidates = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
  }

  static func sanitizedEnvironment(
    from host: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    GitEnvironment.make(GitCommand.controls, host: host)
  }

  static func run(
    runner: any CommandRunner,
    git: String,
    directory: String,
    arguments: [String],
    stdin: Data? = nil,
    timeout: Duration = readTimeout,
    maxOutputBytes: Int = 256 * 1024,
    environment: [String: String]
  ) async throws -> CommandResult {
    let request = CommandRequest(
      git,
      ["-C", directory] + safetyFlags + arguments,
      stdin: stdin,
      timeout: timeout,
      maxOutputBytes: maxOutputBytes,
      environment: environment,
      inheritsEnvironment: false
    )
    do {
      return try await runner.run(request)
    } catch {
      throw SessionHandoffError.gitFailed("Git command timed out or failed to launch.")
    }
  }

  /// Creates a private (`0700`) temporary directory for staging bundles or verification.
  static func makeTempDirectory(prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "\(prefix)-\(UUID().uuidString.lowercased())")
    do {
      try FileManager.default.createDirectory(
        at: url,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
    } catch {
      throw SessionHandoffError.gitFailed("Could not create temporary handoff directory.")
    }
    return url
  }

  /// Resolves the canonical worktree root (`--show-toplevel`) for `directory`, or nil if not a git worktree.
  static func worktreeRoot(
    of directory: String,
    runner: any CommandRunner,
    git: String,
    environment: [String: String]
  ) async -> String? {
    guard SessionHandoffSafety.isSafeRepoPath(directory),
          let realDir = FileAccessPolicy.realPath(directory),
          let result = try? await run(
            runner: runner,
            git: git,
            directory: realDir,
            arguments: ["--no-optional-locks", "rev-parse", "--path-format=absolute", "--show-toplevel"],
            maxOutputBytes: 8 * 1024,
            environment: environment
          ), result.status == 0 else { return nil }
    let root = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard root.hasPrefix("/"), !root.contains("\n") else { return nil }
    return FileAccessPolicy.realPath(root) ?? root
  }

  /// Resolves the main repository root (parent of `--git-common-dir` when inside a linked worktree).
  static func mainRepositoryRoot(
    of worktreeRoot: String,
    runner: any CommandRunner,
    git: String,
    environment: [String: String]
  ) async -> String {
    guard let result = try? await run(
      runner: runner,
      git: git,
      directory: worktreeRoot,
      arguments: ["--no-optional-locks", "rev-parse", "--path-format=absolute", "--git-common-dir"],
      maxOutputBytes: 8 * 1024,
      environment: environment
    ), result.status == 0 else { return worktreeRoot }
    let commonDir = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    let commonURL = URL(fileURLWithPath: commonDir)
    if commonURL.lastPathComponent == ".git" {
      let parent = commonURL.deletingLastPathComponent().path
      return FileAccessPolicy.realPath(parent) ?? parent
    }
    return worktreeRoot
  }

  /// Reads a regular, non-symlink file inside `worktreeRoot` without following any symlink along the path.
  static func readSafeUntrackedFile(
    relativePath: String,
    in worktreeRoot: String,
    maxBytes: Int
  ) throws -> HandoffUntrackedFile {
    let dirFD = try openCanonicalDirectory(worktreeRoot, label: "source worktree root")
    defer { _ = PlatformC.close(dirFD) }

    guard SessionHandoffSafety.isSafeRelativePath(relativePath) else {
      throw SessionHandoffError.refused("Refused unsafe untracked path: \(WireLimits.truncate(relativePath, to: 80)).")
    }
    let fd = PlatformFile.openNoFollowAny(relativePath, at: dirFD, flags: O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else {
      throw openFailure(path: relativePath, code: PlatformC.lastErrno)
    }
    defer { _ = PlatformC.close(fd) }

    let info = try regularFileStat(fd: fd, path: relativePath, maxBytes: maxBytes)
    let data = try readBoundedData(fd: fd, path: relativePath, hintSize: Int(info.st_size), maxBytes: maxBytes)
    if SessionHandoffSafety.looksBinary(data) {
      throw SessionHandoffError.validation(
        SessionHandoffValidationError.binaryContentNotSupported(relativePath).message
      )
    }
    return HandoffUntrackedFile(relativePath: relativePath, content: data, isExecutable: (info.st_mode & S_IXUSR) != 0)
  }

  /// Writes a new file exclusively inside `worktreeRoot` without traversing or creating symlinks.
  static func writeSafeNewFile(
    relativePath: String,
    content: Data,
    executable: Bool,
    in worktreeRoot: String
  ) throws {
    guard SessionHandoffSafety.isSafeRelativePath(relativePath) else {
      throw SessionHandoffError.refused("Refused unsafe path: \(WireLimits.truncate(relativePath, to: 80)).")
    }
    let parts = relativePath.split(separator: "/").map(String.init)
    guard let fileName = parts.last else {
      throw SessionHandoffError.refused("Invalid empty relative file path.")
    }
    let parentFD = try openOrCreateParents(Array(parts.dropLast()), in: worktreeRoot)
    defer { _ = PlatformC.close(parentFD) }

    let mode: mode_t = executable ? 0o755 : 0o644
    let fd = openat(parentFD, fileName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
    guard fd >= 0 else {
      if PlatformC.lastErrno == EEXIST {
        throw SessionHandoffError.conflict(
          "Destination file already exists: \(WireLimits.truncate(relativePath, to: 80))."
        )
      }
      throw SessionHandoffError.refused("Could not create destination file safely.")
    }
    defer { _ = PlatformC.close(fd) }
    try writeAllBytes(content, to: fd)
  }

  private static func openCanonicalDirectory(_ path: String, label: String) throws -> Int32 {
    guard let canonical = FileAccessPolicy.realPath(path) else {
      throw SessionHandoffError.refused("Could not resolve \(label).")
    }
    let fd = PlatformC.open(canonical, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else {
      throw SessionHandoffError.refused("Could not open \(label).")
    }
    return fd
  }

  private static func openFailure(path: String, code: Int32) -> SessionHandoffError {
    let short = WireLimits.truncate(path, to: 80)
    if code == ELOOP {
      return .refused("Refused symlink in untracked file: \(short).")
    }
    return .refused("Could not safely read untracked file: \(short).")
  }

  private static func regularFileStat(fd: Int32, path: String, maxBytes: Int) throws -> PlatformC.Stat {
    var info = PlatformC.Stat()
    guard PlatformC.fstat(fd, &info) == 0 else {
      throw SessionHandoffError.refused("Could not inspect untracked file metadata.")
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
      throw SessionHandoffError.refused("Refused non-regular untracked entry: \(WireLimits.truncate(path, to: 80)).")
    }
    let fileSize = Int(info.st_size)
    if fileSize > maxBytes {
      throw SessionHandoffError.payloadTooLarge(
        SessionHandoffValidationError.untrackedFileTooLarge(path: path, actual: fileSize, limit: maxBytes).message
      )
    }
    return info
  }

  private static func readBoundedData(fd: Int32, path: String, hintSize: Int, maxBytes: Int) throws -> Data {
    var data = Data()
    data.reserveCapacity(min(hintSize, maxBytes))
    var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    while true {
      let count = buffer.withUnsafeMutableBytes { PlatformC.read(fd, $0.baseAddress, $0.count) }
      if count < 0 {
        if PlatformC.lastErrno == EINTR {
          continue
        }
        throw SessionHandoffError.refused("Failed reading untracked file.")
      }
      if count == 0 {
        return data
      }
      if data.count + count > maxBytes {
        throw SessionHandoffError.payloadTooLarge(
          SessionHandoffValidationError.untrackedFileTooLarge(
            path: path, actual: data.count + count, limit: maxBytes
          ).message
        )
      }
      data.append(contentsOf: buffer.prefix(count))
    }
  }

  private static func openOrCreateParents(_ parents: [String], in worktreeRoot: String) throws -> Int32 {
    var currentFD = try openCanonicalDirectory(worktreeRoot, label: "destination worktree")
    for dir in parents {
      if mkdirat(currentFD, dir, 0o755) != 0, PlatformC.lastErrno != EEXIST {
        _ = PlatformC.close(currentFD)
        throw SessionHandoffError.gitFailed("Could not create parent directory in destination worktree.")
      }
      let nextFD = openat(currentFD, dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      _ = PlatformC.close(currentFD)
      guard nextFD >= 0 else {
        throw SessionHandoffError.refused("Refused symlink or invalid parent directory in destination worktree.")
      }
      currentFD = nextFD
    }
    return currentFD
  }

  private static func writeAllBytes(_ content: Data, to fd: Int32) throws {
    var writtenTotal = 0
    try content.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      while writtenTotal < content.count {
        let written = PlatformC.write(fd, base.advanced(by: writtenTotal), content.count - writtenTotal)
        if written < 0 {
          if PlatformC.lastErrno == EINTR {
            continue
          }
          throw SessionHandoffError.gitFailed("Failed writing file in destination worktree.")
        }
        writtenTotal += written
      }
    }
  }
}
