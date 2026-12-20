import Foundation
import TamokProtocol

extension HandoffExporter {
  struct BranchInfo {
    var displayBranch: String
    var bundleRef: String
  }

  func resolveWorktree(for request: HandoffExportRequest) async throws -> String {
    if let sessionId = request.sessionId, !sessionId.isEmpty {
      guard let sessionRoot = await resolveSessionWorktree(sessionId) else {
        throw SessionHandoffError.notFound("Session not found or its folder is not a git worktree.")
      }
      guard let verifiedRoot = await HandoffGit.worktreeRoot(
        of: sessionRoot, runner: runner, git: git, environment: gitEnvironment
      ) else {
        throw SessionHandoffError.refused("The session's folder is not a valid git worktree.")
      }
      return verifiedRoot
    }

    guard let rawPath = request.worktreePath, SessionHandoffSafety.isSafeRepoPath(rawPath) else {
      throw SessionHandoffError.validation("A valid session ID or worktree path is required.")
    }
    guard let canonicalTarget = FileAccessPolicy.realPath(rawPath) else {
      throw SessionHandoffError.notFound("Worktree path does not exist on this host.")
    }
    let allowed = await allowedRoots().compactMap { FileAccessPolicy.realPath($0) }
    guard allowed.contains(where: { $0 == canonicalTarget || FileAccessPolicy.isInside(canonicalTarget, $0) }) else {
      throw SessionHandoffError.refused("Worktree path is outside this host's allowed repositories.")
    }
    guard let verifiedRoot = await HandoffGit.worktreeRoot(
      of: canonicalTarget, runner: runner, git: git, environment: gitEnvironment
    ) else {
      throw SessionHandoffError.refused("The selected path is not a git worktree.")
    }
    return verifiedRoot
  }

  func rejectInProgressConflicts(in root: String) async throws {
    let conflicts = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: ["--no-optional-locks", "diff", "--name-only", "--diff-filter=U", "--"],
      maxOutputBytes: 32 * 1024,
      environment: gitEnvironment
    )
    if conflicts.status == 0, !conflicts.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      throw SessionHandoffError.conflict("Resolve merge conflicts in the source worktree before handing off.")
    }
  }

  func readHeadCommit(in root: String) async throws -> String {
    let head = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: ["--no-optional-locks", "rev-parse", "--verify", "HEAD"],
      maxOutputBytes: 1024,
      environment: gitEnvironment
    )
    let sha = head.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard head.status == 0, SessionHandoffSafety.isValidCommitSHA(sha) else {
      throw SessionHandoffError.refused("Source repository has no commits yet (unborn HEAD).")
    }
    return sha
  }

  func readBranchInfo(in root: String, headCommit: String) async throws -> BranchInfo {
    let sym = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: ["--no-optional-locks", "symbolic-ref", "--quiet", "HEAD"],
      maxOutputBytes: 1024,
      environment: gitEnvironment
    )
    let fullRef = sym.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    if sym.status == 0, fullRef.hasPrefix("refs/heads/"), SessionHandoffSafety.isSafeBundleRef(fullRef) {
      let short = String(fullRef.dropFirst("refs/heads/".count))
      return BranchInfo(displayBranch: short, bundleRef: fullRef)
    }
    return BranchInfo(displayBranch: "detached-\(headCommit.prefix(8))", bundleRef: "HEAD")
  }

  func readOriginURL(in root: String) async -> String? {
    guard let result = try? await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: ["--no-optional-locks", "remote", "get-url", "--", "origin"],
      maxOutputBytes: 2048,
      environment: gitEnvironment
    ), result.status == 0 else { return nil }
    return SessionHandoffSafety.sanitizedRemoteURL(result.stdoutString)
  }

  func readBaseAndCommitCount(in root: String) async -> (baseCommit: String?, unpushedCount: Int) {
    let candidates = ["@{u}", "origin/HEAD", "refs/remotes/origin/main", "refs/remotes/origin/master"]
    var base: String?
    for ref in candidates {
      if let mergeBase = try? await HandoffGit.run(
        runner: runner,
        git: git,
        directory: root,
        arguments: ["--no-optional-locks", "merge-base", "HEAD", ref],
        maxOutputBytes: 1024,
        environment: gitEnvironment
      ), mergeBase.status == 0 {
        let sha = mergeBase.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        if SessionHandoffSafety.isValidCommitSHA(sha) {
          base = sha
          break
        }
      }
    }

    let rangeArgs = base.map { ["\($0)..HEAD"] } ?? ["HEAD"]
    guard let countResult = try? await HandoffGit.run(
            runner: runner,
            git: git,
            directory: root,
            arguments: ["--no-optional-locks", "rev-list", "--count"] + rangeArgs,
            maxOutputBytes: 1024,
            environment: gitEnvironment
          ), countResult.status == 0,
          let count = Int(countResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
    else {
      return (base, 0)
    }
    return (base, max(0, count))
  }

  /// Creates a bounded bundle without packing full history when a remote base exists:
  /// - `baseCommit != nil && unpushedCount == 0`: returns empty `Data()` (destination verifies `headCommit` locally).
  /// - `baseCommit != nil && unpushedCount > 0`: packs incremental `^<baseCommit> <bundleRef>` directly.
  /// - `baseCommit == nil`: packs `<bundleRef>` bounded by `maxBundleBytes`.
  func createBundle(
    in root: String,
    bundleRef: String,
    baseCommit: String?,
    unpushedCount: Int
  ) async throws -> Data {
    if baseCommit != nil, unpushedCount == 0 {
      return Data()
    }

    let tempDir = try HandoffGit.makeTempDirectory(prefix: "tamok-handoff-export")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let bundleURL = tempDir.appending(path: "handoff.bundle")
    let revArgs = if let baseCommit, unpushedCount > 0 {
      ["^\(baseCommit)", bundleRef]
    } else {
      [bundleRef]
    }
    let result = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: ["--no-optional-locks", "bundle", "create", bundleURL.path] + revArgs,
      timeout: HandoffGit.bundleTimeout,
      maxOutputBytes: 32 * 1024,
      environment: gitEnvironment
    )
    guard result.status == 0 else {
      throw SessionHandoffError.gitFailed("Git could not create the handoff bundle.")
    }
    let size = Self.fileSize(of: bundleURL) ?? 0
    guard size > 0, size <= limits.maxBundleBytes,
          let data = try? Data(contentsOf: bundleURL), data.count <= limits.maxBundleBytes
    else {
      throw SessionHandoffError.payloadTooLarge(
        SessionHandoffValidationError.bundleTooLarge(actual: size, limit: limits.maxBundleBytes).message
      )
    }
    return data
  }

  func readUncommittedPatch(in root: String) async throws -> (patch: Data, fileCount: Int) {
    let rawCount = try await validateTrackedUncommittedChanges(in: root)
    guard rawCount > 0 else { return (Data(), 0) }
    let diffResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: [
        "--no-optional-locks", "diff", "--no-ext-diff", "--no-textconv", "--full-index", "HEAD", "--",
      ],
      maxOutputBytes: limits.maxPatchBytes + 1,
      environment: gitEnvironment
    )
    guard diffResult.status == 0 else {
      throw SessionHandoffError.gitFailed("Could not export uncommitted diff.")
    }
    if diffResult.truncated || diffResult.stdout.count > limits.maxPatchBytes {
      throw SessionHandoffError.payloadTooLarge(
        SessionHandoffValidationError.patchTooLarge(
          actual: diffResult.stdout.count, limit: limits.maxPatchBytes
        ).message
      )
    }
    return (diffResult.stdout, rawCount)
  }

  private func validateTrackedUncommittedChanges(in root: String) async throws -> Int {
    let rawResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: ["--no-optional-locks", "diff", "--raw", "--no-ext-diff", "--no-textconv", "HEAD", "--"],
      maxOutputBytes: 256 * 1024,
      environment: gitEnvironment
    )
    guard rawResult.status == 0, !rawResult.truncated else {
      throw SessionHandoffError.gitFailed("Could not inspect uncommitted changes.")
    }
    let rawLines = rawResult.stdoutString.split(separator: "\n", omittingEmptySubsequences: true)
    if rawLines.isEmpty {
      return 0
    }
    for line in rawLines where line.hasPrefix(":120000 ") || line.contains(" 120000 ") {
      throw SessionHandoffError.refused("Symlink modifications cannot be transferred in a session handoff.")
    }

    let numstat = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: ["--no-optional-locks", "diff", "--numstat", "--no-ext-diff", "--no-textconv", "HEAD", "--"],
      maxOutputBytes: 256 * 1024,
      environment: gitEnvironment
    )
    guard numstat.status == 0, !numstat.truncated else {
      throw SessionHandoffError.gitFailed("Could not summarize uncommitted changes.")
    }
    for line in numstat.stdoutString.split(separator: "\n", omittingEmptySubsequences: true)
      where line.hasPrefix("-\t-\t")
    {
      let path = String(line.dropFirst(4))
      throw SessionHandoffError.validation(SessionHandoffValidationError.binaryContentNotSupported(path).message)
    }
    return rawLines.count
  }

  func readUntrackedFiles(in root: String, existingPatchBytes: Int) async throws -> [HandoffUntrackedFile] {
    let listResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: root,
      arguments: ["--no-optional-locks", "ls-files", "--others", "--exclude-standard", "-z"],
      maxOutputBytes: 256 * 1024,
      environment: gitEnvironment
    )
    guard listResult.status == 0, !listResult.truncated else {
      throw SessionHandoffError.gitFailed("Could not list untracked files.")
    }
    let paths = listResult.stdout
      .split(separator: 0, omittingEmptySubsequences: true)
      .compactMap { String(bytes: $0, encoding: .utf8) }
      .sorted()
    if paths.count > limits.maxUntrackedFiles {
      throw SessionHandoffError.payloadTooLarge(
        SessionHandoffValidationError.tooManyUntrackedFiles(
          actual: paths.count, limit: limits.maxUntrackedFiles
        ).message
      )
    }

    var files: [HandoffUntrackedFile] = []
    var totalUncommittedBytes = existingPatchBytes
    for path in paths {
      let file = try HandoffGit.readSafeUntrackedFile(
        relativePath: path, in: root, maxBytes: limits.maxUntrackedFileBytes
      )
      totalUncommittedBytes += file.content.count
      if totalUncommittedBytes > limits.maxPatchBytes {
        throw SessionHandoffError.payloadTooLarge(
          SessionHandoffValidationError.patchTooLarge(
            actual: totalUncommittedBytes, limit: limits.maxPatchBytes
          ).message
        )
      }
      files.append(file)
    }
    return files
  }

  private static func fileSize(of url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
  }
}
