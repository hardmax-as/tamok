import Darwin
import Foundation

/// Options and safety caps for copying ignored or untracked files into a newly created worktree (TAM-278).
nonisolated struct WorktreeFileCopyOptions: Equatable, Sendable {
  static let defaultMaxFileBytes: Int64 = 50 * 1024 * 1024
  static let defaultMaxTotalBytes: Int64 = 200 * 1024 * 1024
  static let defaultMaxFileCount = 2000
  static let skippedIgnoredDirectories: Set<String> = [
    ".git", ".build", "DerivedData", ".swiftpm", "node_modules",
  ]

  var copyIgnored = false
  var copyUntracked = false
  var maxFileBytes: Int64 = defaultMaxFileBytes
  var maxTotalBytes: Int64 = defaultMaxTotalBytes
  var maxFileCount = defaultMaxFileCount
}

/// Summary of a post-creation ignored/untracked file copy pass.
nonisolated struct WorktreeFileCopyReport: Equatable, Sendable {
  var copiedFiles: [String] = []
  var copiedBytes: Int64 = 0
  var clonedCount = 0
  var skippedFiles: [String] = []
  var warnings: [String] = []

  var copiedCount: Int {
    copiedFiles.count
  }

  var skippedCount: Int {
    skippedFiles.count
  }

  var warningSummary: String? {
    guard !warnings.isEmpty else { return nil }
    if warnings.count == 1 {
      return warnings[0]
    }
    return "\(warnings[0]) (\(warnings.count - 1) more notices)"
  }
}

/// Copies selected ignored and/or untracked files after `git worktree add` succeeds.
/// Enforces fail-closed `O_NOFOLLOW` descriptor walks, strict symlink containment, no-overwrite guarantees,
/// and bounded streaming caps.
nonisolated enum LocalWorktreeFileCopy {
  private struct Candidate: Equatable {
    let relativePath: String
    let isIgnored: Bool
  }

  fileprivate struct CopyContext {
    let sourceCanonical: String
    let destinationCanonical: String
    let options: WorktreeFileCopyOptions
  }

  fileprivate struct RelativeComponents {
    let relative: String
    let parents: [String]
    let fileName: String
  }

  private struct WriteTarget {
    let parentFD: Int32
    let mode: mode_t
    let limit: Int64
  }

  private static let gitEnvironment = [
    "PATH": "/usr/bin:/bin",
    "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
    "GIT_ALLOW_PROTOCOL": "",
    "GIT_NO_LAZY_FETCH": "1",
    "GIT_TERMINAL_PROMPT": "0",
  ]

  @concurrent static func copy(
    from sourceRoot: String,
    to destinationRoot: String,
    options: WorktreeFileCopyOptions
  ) async -> WorktreeFileCopyReport {
    guard options.copyIgnored || options.copyUntracked else {
      return WorktreeFileCopyReport()
    }
    guard let sourceCanonical = LocalWorktreeFileIO.canonicalRealPath(sourceRoot),
          let destinationCanonical = LocalWorktreeFileIO.canonicalRealPath(destinationRoot),
          sourceCanonical != destinationCanonical,
          LocalRepositories.directoryExists(sourceCanonical),
          LocalRepositories.directoryExists(destinationCanonical)
    else {
      return WorktreeFileCopyReport(warnings: ["Could not copy files: source or destination folder is unavailable."])
    }

    let candidates = discoverCandidates(in: sourceCanonical, options: options)
    let context = CopyContext(
      sourceCanonical: sourceCanonical,
      destinationCanonical: destinationCanonical,
      options: options
    )
    var report = WorktreeFileCopyReport()
    for candidate in candidates {
      if report.copiedCount >= options.maxFileCount {
        report.skippedFiles.append(candidate.relativePath)
        if !report.warnings.contains(where: { $0.contains("file limit") }) {
          report.warnings.append("Stopped copying after reaching the \(options.maxFileCount)-file limit.")
        }
        continue
      }
      copySingle(candidate, context: context, report: &report)
    }
    return report
  }

  private static func discoverCandidates(in sourceRoot: String, options: WorktreeFileCopyOptions) -> [Candidate] {
    var seen: [String: Bool] = [:]
    if options.copyUntracked {
      for path in listFiles(in: sourceRoot, ignored: false) {
        seen[path] = false
      }
    }
    if options.copyIgnored {
      for path in listFiles(in: sourceRoot, ignored: true) where seen[path] == nil {
        seen[path] = true
      }
    }
    return seen.keys.sorted().map { Candidate(relativePath: $0, isIgnored: seen[$0] ?? false) }
  }

  private static func listFiles(in sourceRoot: String, ignored: Bool) -> [String] {
    var args = [
      "--no-optional-locks", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
      "-C", sourceRoot, "ls-files", "--others", "--exclude-standard", "-z",
    ]
    if ignored {
      args.insert("--ignored", at: args.count - 2)
    }
    guard let data = LocalCommand.read(
      "/usr/bin/git", args, environment: gitEnvironment, timeout: .seconds(15), maxBytes: 16 * 1024 * 1024
    ) else {
      return []
    }
    return data.split(separator: 0).compactMap { slice in
      String(bytes: slice, encoding: .utf8)
    }
  }

  private static func copySingle(
    _ candidate: Candidate,
    context: CopyContext,
    report: inout WorktreeFileCopyReport
  ) {
    let relative = candidate.relativePath
    guard let parsed = safeComponents(relative, skipHeavyIgnoredDirs: candidate.isIgnored) else {
      report.skippedFiles.append(relative)
      return
    }
    guard let srcParentFD = LocalWorktreeFileIO.openDirectoryChain(
      rootPath: context.sourceCanonical, components: parsed.parents, createMissing: false
    ) else {
      report.skippedFiles.append(relative)
      report.warnings.append("Skipped \(relative): source parent is unavailable or traverses a symlink.")
      return
    }
    defer { close(srcParentFD) }

    var sourceStat = stat()
    guard fstatat(srcParentFD, parsed.fileName, &sourceStat, AT_SYMLINK_NOFOLLOW) == 0 else {
      report.skippedFiles.append(relative)
      return
    }
    let fileType = sourceStat.st_mode & S_IFMT
    if fileType == S_IFLNK {
      copySymlink(parsed, srcParentFD: srcParentFD, context: context, report: &report)
    } else if fileType == S_IFREG {
      copyRegularFile(parsed, srcParentFD: srcParentFD, context: context, report: &report)
    } else {
      report.skippedFiles.append(relative)
    }
  }

  private static func copyRegularFile(
    _ item: RelativeComponents,
    srcParentFD: Int32,
    context: CopyContext,
    report: inout WorktreeFileCopyReport
  ) {
    let srcFD = openat(srcParentFD, item.fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard srcFD >= 0 else {
      report.skippedFiles.append(item.relative)
      report.warnings.append("Skipped \(item.relative): could not safely open source file.")
      return
    }
    defer { close(srcFD) }

    var fileStat = stat()
    guard fstat(srcFD, &fileStat) == 0, (fileStat.st_mode & S_IFMT) == S_IFREG else {
      report.skippedFiles.append(item.relative)
      return
    }
    let advertisedSize = Int64(fileStat.st_size)
    if advertisedSize > context.options.maxFileBytes {
      report.skippedFiles.append(item.relative)
      report.warnings.append("Skipped \(item.relative): exceeds the per-file size cap.")
      return
    }
    let remainingBudget = context.options.maxTotalBytes - report.copiedBytes
    if advertisedSize > remainingBudget || remainingBudget < 0 {
      report.skippedFiles.append(item.relative)
      appendTotalCapWarning(to: &report)
      return
    }
    guard let destParentFD = LocalWorktreeFileIO.openDirectoryChain(
      rootPath: context.destinationCanonical, components: item.parents, createMissing: true
    ) else {
      report.skippedFiles.append(item.relative)
      report.warnings.append("Skipped \(item.relative): destination parent traverses a symlink or cannot be created.")
      return
    }
    defer { close(destParentFD) }

    if tryCloneRegularFile(
      item, srcParentFD: srcParentFD, destParentFD: destParentFD,
      advertisedSize: advertisedSize, report: &report
    ) {
      return
    }

    let target = WriteTarget(
      parentFD: destParentFD,
      mode: mode_t(fileStat.st_mode & 0o777),
      limit: min(context.options.maxFileBytes, remainingBudget)
    )
    writeRegularFile(item, srcFD: srcFD, target: target, report: &report)
  }

  private static func tryCloneRegularFile(
    _ item: RelativeComponents,
    srcParentFD: Int32,
    destParentFD: Int32,
    advertisedSize: Int64,
    report: inout WorktreeFileCopyReport
  ) -> Bool {
    switch LocalWorktreeFileIO.cloneRegularFile(
      srcParentFD: srcParentFD,
      srcName: item.fileName,
      destParentFD: destParentFD,
      destName: item.fileName
    ) {
    case .cloned:
      report.copiedFiles.append(item.relative)
      report.copiedBytes += advertisedSize
      report.clonedCount += 1
      return true
    case .alreadyExists:
      report.skippedFiles.append(item.relative)
      return true
    case .unsupported:
      return false
    }
  }

  private static func writeRegularFile(
    _ item: RelativeComponents,
    srcFD: Int32,
    target: WriteTarget,
    report: inout WorktreeFileCopyReport
  ) {
    let destFD = openat(
      target.parentFD, item.fileName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, target.mode
    )
    guard destFD >= 0 else {
      report.skippedFiles.append(item.relative)
      if errno != EEXIST {
        report.warnings.append("Could not create destination for \(item.relative).")
      }
      return
    }
    let result = LocalWorktreeFileIO.streamFile(from: srcFD, to: destFD, limit: target.limit)
    close(destFD)
    switch result {
    case let .copied(written):
      report.copiedFiles.append(item.relative)
      report.copiedBytes += written
    case .exceededLimit:
      unlinkat(target.parentFD, item.fileName, 0)
      report.skippedFiles.append(item.relative)
      report.warnings.append("Skipped \(item.relative): exceeded copy size cap while reading.")
    case .ioError:
      unlinkat(target.parentFD, item.fileName, 0)
      report.skippedFiles.append(item.relative)
      report.warnings.append("Could not copy \(item.relative).")
    }
  }
}

private nonisolated extension LocalWorktreeFileCopy {
  static func copySymlink(
    _ item: RelativeComponents,
    srcParentFD: Int32,
    context: CopyContext,
    report: inout WorktreeFileCopyReport
  ) {
    guard let linkTarget = LocalWorktreeFileIO.readlinkAt(parentFD: srcParentFD, name: item.fileName) else {
      report.skippedFiles.append(item.relative)
      report.warnings.append("Skipped unreadable symlink \(item.relative).")
      return
    }
    guard !linkTarget.isEmpty, !linkTarget.hasPrefix("/") else {
      report.skippedFiles.append(item.relative)
      report.warnings.append("Skipped symlink \(item.relative): target escapes the repository root.")
      return
    }
    var parentURL = URL(filePath: context.sourceCanonical)
    for component in item.parents {
      parentURL.append(component: component)
    }
    let targetPath = parentURL.appending(path: linkTarget).path
    // Fail closed if realpath fails (including dangling/broken symlinks) or escapes sourceCanonical.
    guard let resolvedTarget = LocalWorktreeFileIO.canonicalRealPath(targetPath),
          isPathInside(resolvedTarget, root: context.sourceCanonical)
    else {
      report.skippedFiles.append(item.relative)
      report.warnings.append("Skipped symlink \(item.relative): target is dangling or escapes the repository root.")
      return
    }
    guard let destParentFD = LocalWorktreeFileIO.openDirectoryChain(
      rootPath: context.destinationCanonical, components: item.parents, createMissing: true
    ) else {
      report.skippedFiles.append(item.relative)
      report.warnings.append("Skipped symlink \(item.relative): destination parent traverses a symlink.")
      return
    }
    defer { close(destParentFD) }

    if symlinkat(linkTarget, destParentFD, item.fileName) == 0 {
      report.copiedFiles.append(item.relative)
    } else {
      report.skippedFiles.append(item.relative)
      if errno != EEXIST {
        report.warnings.append("Could not copy symlink \(item.relative).")
      }
    }
  }

  static func safeComponents(_ path: String, skipHeavyIgnoredDirs: Bool) -> RelativeComponents? {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { return nil }
    let parts = path.split(separator: "/").map(String.init)
    guard let fileName = parts.last else { return nil }
    for component in parts {
      if component.isEmpty || component == "." || component == ".." || component == ".git" {
        return nil
      }
      if skipHeavyIgnoredDirs, WorktreeFileCopyOptions.skippedIgnoredDirectories.contains(component) {
        return nil
      }
    }
    return RelativeComponents(relative: path, parents: Array(parts.dropLast()), fileName: fileName)
  }

  static func appendTotalCapWarning(to report: inout WorktreeFileCopyReport) {
    if !report.warnings.contains(where: { $0.contains("total copy size limit") }) {
      report.warnings.append("Skipped remaining files after reaching the total copy size limit.")
    }
  }

  static func isPathInside(_ candidate: String, root: String) -> Bool {
    let prefix = root.hasSuffix("/") ? root : root + "/"
    return candidate.hasPrefix(prefix)
  }
}
