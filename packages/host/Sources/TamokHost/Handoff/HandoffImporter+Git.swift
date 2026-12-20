import Foundation
import TamokProtocol

extension HandoffImporter {
  func validateTargetRepository(_ rawPath: String, expectedRemoteURL: String?) async throws -> String {
    guard SessionHandoffSafety.isSafeRepoPath(rawPath) else {
      throw SessionHandoffError.validation(SessionHandoffValidationError.invalidRepoPath.message)
    }
    guard let canonicalTarget = FileAccessPolicy.realPath(rawPath) else {
      throw SessionHandoffError.notFound("Target repository path does not exist on the destination host.")
    }
    let allowed = await allowedRepoRoots().compactMap { FileAccessPolicy.realPath($0) }
    guard allowed.contains(canonicalTarget) else {
      throw SessionHandoffError.refused("Target repository is not in the destination host's allowed catalog.")
    }
    guard let worktreeRoot = await HandoffGit.worktreeRoot(
      of: canonicalTarget, runner: runner, git: git, environment: gitEnvironment
    ) else {
      throw SessionHandoffError.refused("Target path is not a valid git repository.")
    }
    let mainRoot = await HandoffGit.mainRepositoryRoot(
      of: worktreeRoot, runner: runner, git: git, environment: gitEnvironment
    )
    guard mainRoot == canonicalTarget else {
      throw SessionHandoffError.refused("Target path must be the main repository root.")
    }

    if let expectedKey = SessionHandoffSafety.normalizedRemoteKey(expectedRemoteURL),
       let actualURL = await readOriginURL(in: mainRoot),
       let actualKey = SessionHandoffSafety.normalizedRemoteKey(actualURL),
       expectedKey != actualKey
    {
      throw SessionHandoffError.refused("Destination repository remote does not match the source repository.")
    }
    return mainRoot
  }

  func readOriginURL(in repoRoot: String) async -> String? {
    guard let result = try? await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["--no-optional-locks", "remote", "get-url", "--", "origin"],
      maxOutputBytes: 2048,
      environment: gitEnvironment
    ), result.status == 0 else { return nil }
    return SessionHandoffSafety.sanitizedRemoteURL(result.stdoutString)
  }

  func chooseNewBranch(requested: String?, sourceBranch: String, in repoRoot: String) async throws -> String {
    if let requested {
      guard SessionHandoffSafety.isSafeHandoffBranch(requested) else {
        throw SessionHandoffError.validation(SessionHandoffValidationError.invalidBranchName.message)
      }
      try await ensureBranchDoesNotExist(requested, in: repoRoot)
      return requested
    }

    let baseDate = now()
    let primary = SessionHandoffSafety.worktreeBranchName(sourceBranch: sourceBranch, at: baseDate)
    if await branchExists(primary, in: repoRoot) == false {
      try await verifyValidRefFormat(primary, in: repoRoot)
      return primary
    }

    let suffixed = SessionHandoffSafety.worktreeBranchName(
      sourceBranch: sourceBranch, at: baseDate, suffix: makeSuffix()
    )
    try await ensureBranchDoesNotExist(suffixed, in: repoRoot)
    return suffixed
  }

  func chooseNewWorktreePath(repoRoot: String, branch: String) throws -> String {
    let parent = URL(fileURLWithPath: repoRoot + "-worktrees")
    let slug = branch.replacingOccurrences(of: "/", with: "-")
    let candidate = parent.appending(path: slug).path
    guard SessionHandoffSafety.isSafeRepoPath(candidate),
          !FileManager.default.fileExists(atPath: candidate)
    else {
      throw SessionHandoffError.conflict("Destination worktree folder already exists for branch \(branch).")
    }
    return candidate
  }

  func verifyExistingCommit(_ expectedCommit: String, in repoRoot: String) async throws -> String {
    let result = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["--no-optional-locks", "rev-parse", "--verify", "\(expectedCommit)^{commit}"],
      maxOutputBytes: 1024,
      environment: gitEnvironment
    )
    let resolved = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard result.status == 0, resolved == expectedCommit else {
      throw SessionHandoffError.validation(
        "Destination repository does not have base commit \(expectedCommit.prefix(12)) "
          + "(fetch latest remote commits and retry)."
      )
    }
    return resolved
  }

  func verifyBundleInTempDirectory(
    bundleURL: URL,
    tempDir: URL,
    repoRoot: String,
    expectedRef: String,
    expectedCommit: String
  ) async throws {
    let headsResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: tempDir.path,
      arguments: ["bundle", "list-heads", bundleURL.path],
      timeout: HandoffGit.bundleTimeout,
      maxOutputBytes: 32 * 1024,
      environment: gitEnvironment
    )
    guard headsResult.status == 0 else {
      throw SessionHandoffError.validation("Invalid or corrupted git handoff bundle.")
    }
    let matchedHead = headsResult.stdoutString
      .split(separator: "\n", omittingEmptySubsequences: true)
      .contains { line in
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        return parts.count == 2 && String(parts[0]) == expectedCommit && String(parts[1]) == expectedRef
      }
    guard matchedHead else {
      throw SessionHandoffError.validation("Handoff bundle reference does not match expected commit.")
    }

    let verifyResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["--no-optional-locks", "bundle", "verify", bundleURL.path],
      timeout: HandoffGit.bundleTimeout,
      maxOutputBytes: 32 * 1024,
      environment: gitEnvironment
    )
    guard verifyResult.status == 0 else {
      throw SessionHandoffError.validation(
        "Git bundle verification failed on destination repository (fetch latest remote commits and retry)."
      )
    }
  }

  func unbundleCommit(
    bundleURL: URL,
    bundleRef: String,
    expectedCommit: String,
    in repoRoot: String
  ) async throws -> String {
    let unbundleResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["bundle", "unbundle", bundleURL.path],
      timeout: HandoffGit.bundleTimeout,
      maxOutputBytes: 32 * 1024,
      environment: gitEnvironment
    )
    guard unbundleResult.status == 0 else {
      throw SessionHandoffError.gitFailed("Could not unpack commits from verified handoff bundle.")
    }
    let matched = unbundleResult.stdoutString
      .split(separator: "\n", omittingEmptySubsequences: true)
      .contains { line in
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        return parts.count == 2 && String(parts[0]) == expectedCommit && String(parts[1]) == bundleRef
      }
    guard matched else {
      throw SessionHandoffError.validation("Unpacked handoff commit did not match verified commit hash.")
    }
    return expectedCommit
  }

  func addIsolatedWorktree(repoRoot: String, worktreePath: String, branch: String, commit: String) async throws {
    let addResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["worktree", "add", "-b", branch, "--", worktreePath, commit],
      timeout: HandoffGit.writeTimeout,
      maxOutputBytes: 32 * 1024,
      environment: gitEnvironment
    )
    guard addResult.status == 0 else {
      throw SessionHandoffError.gitFailed("Git could not create the isolated handoff worktree.")
    }
  }

  func applyUncommittedPatch(_ patch: Data, in worktreePath: String) async throws -> Bool {
    guard !patch.isEmpty else { return false }

    let checkResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: worktreePath,
      arguments: ["apply", "--check", "--whitespace=nowarn", "--"],
      stdin: patch,
      timeout: HandoffGit.writeTimeout,
      maxOutputBytes: 32 * 1024,
      environment: gitEnvironment
    )
    guard checkResult.status == 0 else {
      throw SessionHandoffError.conflict(
        "Uncommitted patch could not be applied cleanly; destination worktree was rolled back."
      )
    }

    let applyResult = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: worktreePath,
      arguments: ["apply", "--whitespace=nowarn", "--"],
      stdin: patch,
      timeout: HandoffGit.writeTimeout,
      maxOutputBytes: 32 * 1024,
      environment: gitEnvironment
    )
    guard applyResult.status == 0 else {
      throw SessionHandoffError.conflict(
        "Uncommitted patch failed while applying; destination worktree was rolled back."
      )
    }
    return true
  }

  func rollbackWorktree(repoRoot: String, worktreePath: String, branch: String) async {
    _ = try? await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["worktree", "remove", "--force", "--", worktreePath],
      timeout: HandoffGit.writeTimeout,
      maxOutputBytes: 8 * 1024,
      environment: gitEnvironment
    )
    try? FileManager.default.removeItem(atPath: worktreePath)
    _ = try? await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["worktree", "prune"],
      timeout: HandoffGit.readTimeout,
      maxOutputBytes: 8 * 1024,
      environment: gitEnvironment
    )
    _ = try? await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["branch", "-D", "--", branch],
      timeout: HandoffGit.readTimeout,
      maxOutputBytes: 8 * 1024,
      environment: gitEnvironment
    )
  }

  private func verifyValidRefFormat(_ branch: String, in repoRoot: String) async throws {
    let check = try await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["--no-optional-locks", "check-ref-format", "--branch", branch],
      maxOutputBytes: 1024,
      environment: gitEnvironment
    )
    guard check.status == 0 else {
      throw SessionHandoffError.validation(SessionHandoffValidationError.invalidBranchName.message)
    }
  }

  private func branchExists(_ branch: String, in repoRoot: String) async -> Bool {
    guard let check = try? await HandoffGit.run(
      runner: runner,
      git: git,
      directory: repoRoot,
      arguments: ["--no-optional-locks", "show-ref", "--verify", "--quiet", "refs/heads/\(branch)"],
      maxOutputBytes: 1024,
      environment: gitEnvironment
    ) else { return true }
    return check.status == 0
  }

  private func ensureBranchDoesNotExist(_ branch: String, in repoRoot: String) async throws {
    try await verifyValidRefFormat(branch, in: repoRoot)
    if await branchExists(branch, in: repoRoot) {
      throw SessionHandoffError.conflict("Branch \(branch) already exists on the destination host.")
    }
  }
}
