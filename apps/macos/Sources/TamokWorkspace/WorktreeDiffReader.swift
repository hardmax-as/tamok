import Foundation

/// Outcome of loading a worktree's changed-file summary off MainActor.
nonisolated enum WorktreeDiffLoadResult: Equatable, Sendable {
  case notGitRepository
  case onDefaultBranch(branch: String)
  case noBaseBranch(String)
  case empty(branch: String?, baseRef: String?)
  case loaded(WorktreeDiffSummary)
  case failed(String)
}

/// Parameters for loading a single file's unified diff off MainActor.
nonisolated struct WorktreeFileDiffRequest: Sendable {
  let root: String
  let file: WorktreeDiffFile
  let scope: WorktreeDiffScope
  let mergeBase: String?
  let unborn: Bool
  let limits: WorktreeDiffLimits
}

/// Async, off-MainActor reader for working-tree and branch diffs in a local Git worktree.
nonisolated enum WorktreeDiffReader {
  private static let protectedBranches: Set<String> = ["main", "master"]

  @concurrent static func loadSummary(
    root: String,
    scope: WorktreeDiffScope,
    configuredBaseBranch: String? = nil,
    limits: WorktreeDiffLimits = .default
  ) async -> WorktreeDiffLoadResult {
    guard let resolvedRoot = WorktreeDirectoryReader.strictRealpath(root),
          LocalRepositories.directoryExists(resolvedRoot),
          let topOutput = WorktreeDiffGit.run(
            root: resolvedRoot,
            arguments: ["rev-parse", "--path-format=absolute", "--show-toplevel"],
            options: .init(timeout: limits.commandTimeout, maxBytes: 8192)
          )
    else { return .notGitRepository }
    let topPath = WorktreeDiffScrubber.decodeUTF8Lossy(topOutput.data).trimmingCharacters(in: .whitespacesAndNewlines)
    guard topPath.hasPrefix("/") else { return .notGitRepository }
    let worktreeRoot = WorktreeDirectoryReader.strictRealpath(topPath) ?? topPath
    let branch = currentBranch(root: worktreeRoot, timeout: limits.commandTimeout)
    let unborn = WorktreeDiffGit.run(
      root: worktreeRoot,
      arguments: ["rev-parse", "--verify", "--quiet", "HEAD"],
      options: .init(timeout: limits.commandTimeout, maxBytes: 128)
    ) == nil
    switch scope {
    case .workingTree:
      return loadWorkingTreeSummary(root: worktreeRoot, branch: branch, unborn: unborn, limits: limits)
    case .branch:
      return loadBranchSummary(
        root: worktreeRoot, branch: branch, unborn: unborn, configuredBaseBranch: configuredBaseBranch, limits: limits
      )
    }
  }

  @concurrent static func loadFileDiff(_ request: WorktreeFileDiffRequest) async -> WorktreeFileDiffContent {
    guard WorktreeDiffScrubber.isSafeRelativePath(request.file.path),
          let resolvedRoot = WorktreeDirectoryReader.strictRealpath(request.root)
    else { return .refused("This file path is outside the worktree.") }
    if request.scope == .workingTree, request.file.status == .untracked || (request.unborn && !request.file.isStaged) {
      return WorktreeDiffGit.readUntrackedFile(
        relativePath: request.file.path, resolvedRoot: resolvedRoot, limits: request.limits
      )
    }
    return readGitDiff(resolvedRoot: resolvedRoot, request: request)
  }

  private static func loadWorkingTreeSummary(
    root: String, branch: String?, unborn: Bool, limits: WorktreeDiffLimits
  ) -> WorktreeDiffLoadResult {
    guard let statusOutput = WorktreeDiffGit.run(
      root: root,
      arguments: ["status", "--porcelain=v1", "-z", "--untracked-files=all"],
      options: .init(timeout: limits.commandTimeout, maxBytes: 2 * 1024 * 1024, allowTruncation: true)
    ) else { return .failed("Could not read Git status for this worktree.") }
    var files = WorktreeDiffParser.parsePorcelainStatus(statusOutput.data)
    let numstatArgs = (unborn ? ["diff", "--cached", "--numstat", "-z", "-M"] : [
      "diff",
      "HEAD",
      "--numstat",
      "-z",
      "-M",
    ])
      + WorktreeDiffGit.diffSafety + ["--"]
    let numstatMap = WorktreeDiffGit.run(
      root: root,
      arguments: numstatArgs,
      options: .init(timeout: limits.commandTimeout, maxBytes: 1024 * 1024, allowTruncation: true)
    ).map { WorktreeDiffParser.parseNumstat($0.data) } ?? [:]
    let totalFiles = files.count
    let truncatedFiles = totalFiles > limits.maxFiles || statusOutput.truncated
    files = Array(files.prefix(limits.maxFiles))
    applyStats(to: &files, numstatMap: numstatMap, root: root, includeUntracked: true, limits: limits)
    guard !files.isEmpty else { return .empty(branch: branch, baseRef: nil) }
    return .loaded(WorktreeDiffSummary(
      scope: .workingTree, branch: branch, baseRef: nil, mergeBase: nil, unborn: unborn,
      files: files, totalFiles: totalFiles, truncatedFiles: truncatedFiles
    ))
  }

  private static func loadBranchSummary(
    root: String, branch: String?, unborn: Bool, configuredBaseBranch: String?, limits: WorktreeDiffLimits
  ) -> WorktreeDiffLoadResult {
    guard !unborn else { return .empty(branch: branch, baseRef: nil) }
    let defaultRef = resolveDefaultBranchRef(root: root, timeout: limits.commandTimeout)
    let customBase = configuredBaseBranch.flatMap { WorktreeDiffScrubber.isPlainBranchName($0) ? $0 : nil }
    let onDefault = branch.map { current in
      let matchesDefault = protectedBranches.contains(current) || current == defaultRef?.name
      return matchesDefault && (customBase == nil || customBase == current)
    } ?? false
    if onDefault, let branch {
      return .onDefaultBranch(branch: branch)
    }
    guard let base = resolveBaseRef(
      root: root, configuredBase: customBase, defaultRef: defaultRef, timeout: limits.commandTimeout
    ) else {
      return .noBaseBranch("No base branch (main, master, or upstream) was found to compare against.")
    }
    guard let mergeBase = resolveMergeBase(root: root, baseRef: base.ref, timeout: limits.commandTimeout) else {
      return .noBaseBranch("This branch shares no common history with \(base.display).")
    }
    let range = "\(mergeBase)..HEAD"
    guard let nameOutput = WorktreeDiffGit.run(
      root: root,
      arguments: ["diff", "--name-status", "-z", "-M"] + WorktreeDiffGit.diffSafety + [range, "--"],
      options: .init(timeout: limits.commandTimeout, maxBytes: 1024 * 1024, allowTruncation: true)
    ) else { return .failed("Could not compute branch diff against \(base.display).") }
    var files = WorktreeDiffParser.parseNameStatus(nameOutput.data)
    let numstatMap = WorktreeDiffGit.run(
      root: root,
      arguments: ["diff", "--numstat", "-z", "-M"] + WorktreeDiffGit.diffSafety + [range, "--"],
      options: .init(timeout: limits.commandTimeout, maxBytes: 1024 * 1024, allowTruncation: true)
    ).map { WorktreeDiffParser.parseNumstat($0.data) } ?? [:]
    let totalFiles = files.count
    let truncatedFiles = totalFiles > limits.maxFiles || nameOutput.truncated
    files = Array(files.prefix(limits.maxFiles))
    applyStats(to: &files, numstatMap: numstatMap, root: root, includeUntracked: false, limits: limits)
    guard !files.isEmpty else { return .empty(branch: branch, baseRef: base.display) }
    return .loaded(WorktreeDiffSummary(
      scope: .branch, branch: branch, baseRef: base.display, mergeBase: mergeBase, unborn: false,
      files: files, totalFiles: totalFiles, truncatedFiles: truncatedFiles
    ))
  }

  private static func applyStats(
    to files: inout [WorktreeDiffFile],
    numstatMap: [String: WorktreeDiffParser.NumstatEntry],
    root: String,
    includeUntracked: Bool,
    limits: WorktreeDiffLimits
  ) {
    for index in files.indices {
      if let entry = numstatMap[files[index].path] {
        files[index].additions = entry.additions
        files[index].deletions = entry.deletions
        files[index].isBinary = entry.isBinary
      } else if includeUntracked, files[index].status == .untracked {
        let stats = WorktreeDiffGit.untrackedStats(
          relativePath: files[index].path, resolvedRoot: root, maxBytes: limits.maxDiffBytes
        )
        files[index].additions = stats.lines
        files[index].deletions = stats.lines == nil ? nil : 0
        files[index].isBinary = stats.isBinary
      }
    }
  }

  private static func readGitDiff(
    resolvedRoot: String, request: WorktreeFileDiffRequest
  ) -> WorktreeFileDiffContent {
    let paths = [request.file.originalPath, request.file.path].compactMap { path -> String? in
      guard let path, WorktreeDiffScrubber.isSafeRelativePath(path) else { return nil }
      return path
    }
    guard !paths.isEmpty else { return .refused("Invalid file path.") }
    let opts = WorktreeDiffGit.RunOptions(
      timeout: request.limits.commandTimeout, maxBytes: request.limits.maxDiffBytes, allowTruncation: true
    )
    guard let output = runDiffCommand(resolvedRoot: resolvedRoot, paths: paths, request: request, options: opts) else {
      return .refused("Could not read diff for this file.")
    }
    let text = WorktreeDiffGit.decodeUTF8(output.data, truncated: output.truncated)
    let parsed = WorktreeDiffParser.parseUnifiedDiff(text, limits: request.limits, wasByteTruncated: output.truncated)
    if parsed.isBinary {
      return .binary(size: WorktreeDiffGit.regularFileSize(relativePath: request.file.path, resolvedRoot: resolvedRoot))
    }
    if parsed.isSymlink {
      let target = parsed.symlinkTarget ?? parsed.oldSymlinkTarget ?? ""
      let escapes = !WorktreeDirectoryReader.isWithinRoot(
        resolvedRoot + "/" + request.file.path,
        resolvedRoot: resolvedRoot
      )
      return .symlink(target: target, oldTarget: parsed.oldSymlinkTarget, escapesRoot: escapes)
    }
    return parsed.lines.isEmpty ? .empty : .unified(parsed)
  }

  private static func runDiffCommand(
    resolvedRoot: String,
    paths: [String],
    request: WorktreeFileDiffRequest,
    options: WorktreeDiffGit.RunOptions
  ) -> WorktreeDiffGit.CommandOutput? {
    switch request.scope {
    case .workingTree:
      let primaryArgs = (request.unborn ? ["diff", "--cached", "-M"] : ["diff", "HEAD", "-M"])
        + WorktreeDiffGit.diffSafety + ["--"] + paths
      let primary = WorktreeDiffGit.run(root: resolvedRoot, arguments: primaryArgs, options: options)
      if let primary, !primary.data.isEmpty || !request.file.isStaged || request.unborn {
        return primary
      }
      let cachedArgs = ["diff", "--cached", "-M"] + WorktreeDiffGit.diffSafety + ["--"] + paths
      return WorktreeDiffGit.run(root: resolvedRoot, arguments: cachedArgs, options: options)
    case .branch:
      guard let mergeBase = request.mergeBase else { return nil }
      let args = ["diff", "-M"] + WorktreeDiffGit.diffSafety + ["\(mergeBase)..HEAD", "--"] + paths
      return WorktreeDiffGit.run(root: resolvedRoot, arguments: args, options: options)
    }
  }
}

private nonisolated extension WorktreeDiffReader {
  static func currentBranch(root: String, timeout: Duration) -> String? {
    if let output = WorktreeDiffGit.run(
      root: root, arguments: ["symbolic-ref", "--short", "-q", "HEAD"],
      options: .init(timeout: timeout, maxBytes: 512)
    ) {
      let name = WorktreeDiffScrubber.scrubSingleLine(WorktreeDiffScrubber.decodeUTF8Lossy(output.data), limit: 255)
      if !name.isEmpty {
        return name
      }
    }
    if let output = WorktreeDiffGit.run(
      root: root, arguments: ["rev-parse", "--short", "HEAD"],
      options: .init(timeout: timeout, maxBytes: 128)
    ) {
      let sha = WorktreeDiffScrubber.scrubSingleLine(WorktreeDiffScrubber.decodeUTF8Lossy(output.data), limit: 64)
      if !sha.isEmpty {
        return sha
      }
    }
    return nil
  }

  static func resolveDefaultBranchRef(root: String, timeout: Duration) -> (name: String, ref: String)? {
    if let sym = WorktreeDiffGit.run(
      root: root, arguments: ["symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD"],
      options: .init(timeout: timeout, maxBytes: 512)
    ) {
      let ref = WorktreeDiffScrubber.decodeUTF8Lossy(sym.data).trimmingCharacters(in: .whitespacesAndNewlines)
      if ref.hasPrefix("origin/"), WorktreeDiffScrubber.isPlainBranchName(ref) {
        return (String(ref.dropFirst("origin/".count)), ref)
      }
    }
    let candidates = [
      "refs/remotes/origin/main", "refs/remotes/origin/master", "refs/heads/main", "refs/heads/master",
    ]
    guard let refs = WorktreeDiffGit.run(
      root: root, arguments: ["for-each-ref", "--format=%(refname)"] + candidates,
      options: .init(timeout: timeout, maxBytes: 4096)
    ) else { return nil }
    let existing = Set(WorktreeDiffScrubber.decodeUTF8Lossy(refs.data).split(separator: "\n").map(String.init))
    guard let full = candidates.first(where: existing.contains) else { return nil }
    let short = full.replacingOccurrences(of: "refs/remotes/", with: "")
      .replacingOccurrences(of: "refs/heads/", with: "")
    return ((short as NSString).lastPathComponent, short)
  }

  static func resolveBaseRef(
    root: String, configuredBase: String?, defaultRef: (name: String, ref: String)?, timeout: Duration
  ) -> (display: String, ref: String)? {
    if let configured = configuredBase {
      let attempts: [(ref: String, display: String)] = configured.hasPrefix("origin/")
        ? [("refs/remotes/\(configured)", configured)]
        : [("refs/remotes/origin/\(configured)", "origin/\(configured)"), ("refs/heads/\(configured)", configured)]
      for attempt in attempts where refExists(root: root, ref: attempt.ref, timeout: timeout) {
        return (WorktreeDiffScrubber.scrubSingleLine(attempt.display, limit: 255), attempt.ref)
      }
    }
    if let defaultRef {
      let full = defaultRef.ref.hasPrefix("origin/")
        ? "refs/remotes/\(defaultRef.ref)" : "refs/heads/\(defaultRef.ref)"
      return (WorktreeDiffScrubber.scrubSingleLine(defaultRef.ref, limit: 255), full)
    }
    if let upstream = WorktreeDiffGit.run(
      root: root, arguments: ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
      options: .init(timeout: timeout, maxBytes: 512)
    ) {
      let name = WorktreeDiffScrubber.decodeUTF8Lossy(upstream.data).trimmingCharacters(in: .whitespacesAndNewlines)
      if WorktreeDiffScrubber.isPlainBranchName(name) {
        let full = "refs/remotes/\(name)"
        if refExists(root: root, ref: full, timeout: timeout) {
          return (WorktreeDiffScrubber.scrubSingleLine(name, limit: 255), full)
        }
      }
    }
    return nil
  }

  static func refExists(root: String, ref: String, timeout: Duration) -> Bool {
    WorktreeDiffGit.run(
      root: root, arguments: ["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"],
      options: .init(timeout: timeout, maxBytes: 128)
    ) != nil
  }

  static func resolveMergeBase(root: String, baseRef: String, timeout: Duration) -> String? {
    guard let output = WorktreeDiffGit.run(
      root: root, arguments: ["merge-base", baseRef, "HEAD"],
      options: .init(timeout: timeout, maxBytes: 256)
    ) else { return nil }
    let sha = WorktreeDiffScrubber.decodeUTF8Lossy(output.data).trimmingCharacters(in: .whitespacesAndNewlines)
    guard [40, 64].contains(sha.count), sha.allSatisfy(\.isHexDigit) else { return nil }
    return sha
  }
}
