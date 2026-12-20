import Darwin
import Foundation

/// Read-only, environment-sanitized Git runner and symlink-safe untracked file reader.
nonisolated enum WorktreeDiffGit {
  struct CommandOutput: Equatable, Sendable {
    let data: Data
    let truncated: Bool
    let status: Int32
  }

  struct RunOptions: Sendable {
    var timeout: Duration = WorktreeDiffLimits.default.commandTimeout
    var maxBytes: Int = WorktreeDiffLimits.default.maxDiffBytes
    var accept: Set<Int32> = [0]
    var allowTruncation = false
  }

  static let diffSafety = ["--no-color", "--no-ext-diff", "--no-textconv"]

  private static let keptEnvironmentKeys: Set<String> = [
    "HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING",
  ]

  private static let controlEnvironment: [String: String] = [
    "GIT_OPTIONAL_LOCKS": "0",
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_LITERAL_PATHSPECS": "1",
    "GIT_PAGER": "cat",
    "GIT_EDITOR": "true",
    "GIT_ASKPASS": "true",
    "LC_ALL": "C",
  ]

  /// Complete environment passed to git children: strips `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, etc.
  static func sanitizedEnvironment(
    host: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    host.filter { keptEnvironmentKeys.contains($0.key) }
      .merging(controlEnvironment) { _, control in control }
  }

  static func run(
    root: String,
    arguments: [String],
    options: RunOptions = RunOptions()
  ) -> CommandOutput? {
    let process = Process()
    let pipe = ProcessLaunch.pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = [
      "-C", root, "--no-optional-locks",
      "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
      "-c", "core.quotepath=false", "-c", "color.ui=false",
    ] + arguments
    process.environment = sanitizedEnvironment()
    process.standardOutput = pipe
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do { try process.run() } catch { return nil }
    defer {
      if process.isRunning {
        process.terminate()
      }
    }
    return readPipe(
      fd: pipe.fileHandleForReading.fileDescriptor,
      process: process,
      exited: exited,
      options: options
    )
  }

  private static func readPipe(
    fd: Int32,
    process: Process,
    exited: DispatchSemaphore,
    options: RunOptions
  ) -> CommandOutput? {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let deadline = ContinuousClock.now + options.timeout
    while ContinuousClock.now < deadline {
      if Task.isCancelled {
        return nil
      }
      let ready = poll(&descriptor, 1, 50)
      if ready == 0 || (ready < 0 && errno == EINTR) {
        continue
      }
      guard ready > 0 else { return nil }
      let count = Darwin.read(fd, &buffer, buffer.count)
      guard count >= 0 else { return nil }
      if count == 0 {
        guard exited.wait(timeout: .now() + .milliseconds(250)) == .success,
              options.accept.contains(process.terminationStatus)
        else { return nil }
        return CommandOutput(data: result, truncated: false, status: process.terminationStatus)
      }
      result.append(contentsOf: buffer.prefix(count))
      if result.count > options.maxBytes {
        process.terminate()
        guard options.allowTruncation else { return nil }
        return CommandOutput(data: Data(result.prefix(options.maxBytes)), truncated: true, status: 0)
      }
    }
    return nil
  }

  /// Safely reads an untracked file using `lstat` + `O_NOFOLLOW`, rejecting symlink escapes and binaries.
  static func readUntrackedFile(
    relativePath: String, resolvedRoot: String, limits: WorktreeDiffLimits = .default
  ) -> WorktreeFileDiffContent {
    guard let candidate = containedParentCandidate(relativePath: relativePath, resolvedRoot: resolvedRoot) else {
      return .refused("This path points outside the worktree.")
    }
    var linkStat = stat()
    guard lstat(candidate, &linkStat) == 0 else { return .refused("File could not be inspected.") }
    let fileType = linkStat.st_mode & S_IFMT
    if fileType == S_IFLNK {
      let target = readSymlinkTarget(at: candidate)
      let escapes = !WorktreeDirectoryReader.isWithinRoot(candidate, resolvedRoot: resolvedRoot)
      return .symlink(target: target, oldTarget: nil, escapesRoot: escapes)
    }
    guard fileType == S_IFREG else { return .refused("Only regular files and symlinks can be diffed.") }
    let fd = open(candidate, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return .refused("File could not be opened safely.") }
    defer { close(fd) }
    var fileStat = stat()
    guard fstat(fd, &fileStat) == 0, fileStat.st_mode & S_IFMT == S_IFREG else {
      return .refused("Only regular files can be diffed.")
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    let limit = max(1, limits.maxDiffBytes)
    guard let bytes = try? handle.read(upToCount: limit + 1) else {
      return .refused("File could not be read.")
    }
    let byteTruncated = bytes.count > limit
    let sample = byteTruncated ? Data(bytes.prefix(limit)) : bytes
    if sample.prefix(8192).contains(0) {
      return .binary(size: fileStat.st_size)
    }
    guard let decoded = decodeStrictUTF8(sample, truncated: byteTruncated) else {
      return .binary(size: fileStat.st_size)
    }
    return syntheticAddedDiff(decoded: decoded, byteTruncated: byteTruncated, limits: limits)
  }

  static func untrackedStats(
    relativePath: String, resolvedRoot: String, maxBytes: Int
  ) -> (lines: Int?, isBinary: Bool) {
    guard let candidate = containedParentCandidate(relativePath: relativePath, resolvedRoot: resolvedRoot) else {
      return (nil, false)
    }
    var st = stat()
    guard lstat(candidate, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return (nil, false) }
    let fd = open(candidate, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return (nil, false) }
    defer { close(fd) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    guard let bytes = try? handle.read(upToCount: max(1, maxBytes)) else { return (nil, false) }
    if bytes.prefix(8192).contains(0) {
      return (nil, true)
    }
    if bytes.isEmpty {
      return (0, false)
    }
    let newlines = bytes.count(where: { $0 == 0x0A })
    return (bytes.last == 0x0A ? newlines : newlines + 1, false)
  }

  static func regularFileSize(relativePath: String, resolvedRoot: String) -> Int64? {
    guard let candidate = containedParentCandidate(relativePath: relativePath, resolvedRoot: resolvedRoot) else {
      return nil
    }
    var st = stat()
    guard lstat(candidate, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
    return st.st_size
  }

  static func decodeUTF8(_ data: Data, truncated: Bool) -> String {
    if let strict = decodeStrictUTF8(data, truncated: truncated) {
      return strict
    }
    return WorktreeDiffScrubber.decodeUTF8Lossy(data)
  }

  private static func decodeStrictUTF8(_ data: Data, truncated: Bool) -> String? {
    if !truncated {
      return String(bytes: data, encoding: .utf8)
    }
    for drop in 0 ... min(3, data.count) {
      if let decoded = String(bytes: data.dropLast(drop), encoding: .utf8) {
        return decoded
      }
    }
    return nil
  }

  private static func syntheticAddedDiff(
    decoded: String, byteTruncated: Bool, limits: WorktreeDiffLimits
  ) -> WorktreeFileDiffContent {
    if decoded.isEmpty {
      return .empty
    }
    var rawLines = decoded.split(separator: "\n", omittingEmptySubsequences: false)
    if rawLines.last?.isEmpty == true {
      rawLines.removeLast()
    }
    let lineTruncated = rawLines.count > limits.maxDiffLines
    let visible = rawLines.prefix(limits.maxDiffLines)
    var lines: [WorktreeDiffLine] = [
      WorktreeDiffLine(id: 0, kind: .hunk, text: "@@ -0,0 +1,\(visible.count) @@", oldLine: nil, newLine: nil),
    ]
    for (idx, raw) in visible.enumerated() {
      let stripped = raw.hasSuffix("\r") ? raw.dropLast() : raw
      let text = WorktreeDiffScrubber.scrubDiffLine(String(stripped), limit: limits.maxLineCharacters)
      lines.append(WorktreeDiffLine(id: idx + 1, kind: .added, text: text, oldLine: nil, newLine: idx + 1))
    }
    let notice: String? = if lineTruncated {
      "Showing first \(visible.count) lines (capped at \(limits.maxDiffLines) lines)."
    } else if byteTruncated {
      "Showing first \(visible.count) lines (capped at "
        + "\(WorkspaceLocale.fileBytes(Int64(limits.maxDiffBytes))))."
    } else {
      nil
    }
    return .unified(WorktreeParsedDiff(
      lines: lines, truncated: byteTruncated || lineTruncated, truncationNotice: notice,
      isBinary: false, isSymlink: false, symlinkTarget: nil, oldSymlinkTarget: nil
    ))
  }

  private static func containedParentCandidate(relativePath: String, resolvedRoot: String) -> String? {
    guard WorktreeDiffScrubber.isSafeRelativePath(relativePath) else { return nil }
    let parts = relativePath.split(separator: "/")
    guard let leaf = parts.last else { return nil }
    let parentRelative = parts.dropLast().joined(separator: "/")
    guard let resolvedParent = WorktreeDirectoryReader.containedPath(
      relativePath: parentRelative, resolvedRoot: resolvedRoot
    ) else { return nil }
    return resolvedParent + "/" + leaf
  }

  private static func readSymlinkTarget(at path: String) -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
    let length = readlink(path, &buffer, Int(PATH_MAX))
    guard length > 0 else { return "(unreadable symlink)" }
    let raw = WorktreeDiffScrubber.decodeUTF8Lossy(Data(buffer.prefix(length).map { UInt8(bitPattern: $0) }))
    return WorktreeDiffScrubber.scrubSingleLine(raw)
  }
}
