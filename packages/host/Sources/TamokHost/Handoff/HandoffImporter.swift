import Foundation
import TamokProtocol

/// Explicit-action destination importer that verifies a handoff bundle, creates an isolated new worktree
/// and `handoff/...` branch, applies uncommitted changes, rolls back cleanly on any failure, and audits every run.
public struct HandoffImporter: Sendable {
  let runner: any CommandRunner
  let git: String
  let gitEnvironment: [String: String]
  let limits: HandoffExporter.Limits
  let allowedRepoRoots: @Sendable () async -> [String]
  let audit: AuditLog?
  let now: @Sendable () -> Date
  let makeSuffix: @Sendable () -> String

  public init(
    runner: any CommandRunner = ProcessCommandRunner(),
    git: String? = nil,
    hostEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    limits: HandoffExporter.Limits = HandoffExporter.Limits(),
    allowedRepoRoots: @escaping @Sendable () async -> [String],
    audit: AuditLog? = nil,
    now: @escaping @Sendable () -> Date = { Date() },
    makeSuffix: @escaping @Sendable () -> String = { String(UUID().uuidString.lowercased().prefix(6)) }
  ) {
    self.runner = runner
    self.git = git ?? HandoffGit.defaultGitExecutable()
    gitEnvironment = HandoffGit.sanitizedEnvironment(from: hostEnvironment)
    self.limits = limits
    self.allowedRepoRoots = allowedRepoRoots
    self.audit = audit
    self.now = now
    self.makeSuffix = makeSuffix
  }

  /// Imports a verified handoff payload into a brand-new isolated worktree and branch.
  public func importHandoff(_ request: HandoffImportRequest, deviceId: String) async throws -> HandoffImportResponse {
    try validateImport(request)
    let summary = request.handoff.summary
    let actualBytes = Self.actualPayloadBytes(request.handoff)
    let intentDetail = "repo=\(request.targetRepoPath) sourceBranch=\(summary.sourceBranch)"
    try await recordImportIntent(deviceId: deviceId, bytes: actualBytes, detail: intentDetail)

    do {
      let response = try await performImport(request)
      let detail = "repo=\(response.repoPath) branch=\(response.branch) "
        + "patch=\(response.appliedPatch) untracked=\(response.appliedUntrackedCount)"
      await recordImportOutcome(
        deviceId: deviceId, bytes: actualBytes, result: "ok", detail: detail
      )
      return response
    } catch let error as SessionHandoffError {
      await recordImportOutcome(
        deviceId: deviceId, bytes: actualBytes, result: error.auditCode, detail: intentDetail
      )
      throw error
    } catch {
      let wrapped = SessionHandoffError.gitFailed("Handoff import failed unexpectedly.")
      await recordImportOutcome(
        deviceId: deviceId, bytes: actualBytes, result: wrapped.auditCode, detail: intentDetail
      )
      throw wrapped
    }
  }

  private static func actualPayloadBytes(_ payload: HandoffExportResponse) -> Int {
    payload.bundleData.count
      + payload.uncommittedPatch.count
      + payload.untrackedFiles.reduce(0) { $0 + $1.content.count }
  }

  private func validateImport(_ request: HandoffImportRequest) throws {
    do {
      try SessionHandoffSafety.validateImportRequest(
        request, maxBundleBytes: limits.maxBundleBytes, maxPatchBytes: limits.maxPatchBytes
      )
    } catch let validationError {
      switch validationError {
      case .bundleTooLarge, .patchTooLarge, .tooManyUntrackedFiles, .untrackedFileTooLarge:
        throw SessionHandoffError.payloadTooLarge(validationError.message)
      default:
        throw SessionHandoffError.validation(validationError.message)
      }
    }
  }

  private func recordImportIntent(deviceId: String, bytes: Int, detail: String) async throws {
    guard let audit else { return }
    let entry = AuditEntry(
      time: now(), deviceId: deviceId, sessionId: "",
      kind: .handoffImport, byteCount: bytes, result: AuditEntry.requested, detail: detail
    )
    do {
      try await audit.recordIntent(entry)
    } catch {
      throw SessionHandoffError.refused(AuditLog.unavailable.message)
    }
  }

  private func recordImportOutcome(deviceId: String, bytes: Int, result: String, detail: String) async {
    guard let audit else { return }
    await audit.recordOutcome(AuditEntry(
      time: now(), deviceId: deviceId, sessionId: "",
      kind: .handoffImport, byteCount: bytes, result: result, detail: detail
    ))
  }

  private func performImport(_ request: HandoffImportRequest) async throws -> HandoffImportResponse {
    let repoRoot = try await validateTargetRepository(
      request.targetRepoPath, expectedRemoteURL: request.handoff.summary.remoteURL
    )
    let branch = try await chooseNewBranch(
      requested: request.branchName, sourceBranch: request.handoff.summary.sourceBranch, in: repoRoot
    )
    let worktreePath = try chooseNewWorktreePath(repoRoot: repoRoot, branch: branch)

    let fetchedCommit: String
    if request.handoff.bundleData.isEmpty {
      fetchedCommit = try await verifyExistingCommit(request.handoff.summary.headCommit, in: repoRoot)
    } else {
      let tempDir = try HandoffGit.makeTempDirectory(prefix: "tamok-handoff-import")
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let bundleURL = tempDir.appending(path: "handoff.bundle")
      try SecureFile.write(request.handoff.bundleData, to: bundleURL)
      try await verifyBundleInTempDirectory(
        bundleURL: bundleURL, tempDir: tempDir, repoRoot: repoRoot,
        expectedRef: request.handoff.bundleRef, expectedCommit: request.handoff.summary.headCommit
      )
      fetchedCommit = try await unbundleCommit(
        bundleURL: bundleURL, bundleRef: request.handoff.bundleRef,
        expectedCommit: request.handoff.summary.headCommit, in: repoRoot
      )
    }
    try await addIsolatedWorktree(repoRoot: repoRoot, worktreePath: worktreePath, branch: branch, commit: fetchedCommit)

    do {
      return try await populateWorktree(
        request: request, repoRoot: repoRoot, worktreePath: worktreePath, branch: branch, commit: fetchedCommit
      )
    } catch {
      await rollbackWorktree(repoRoot: repoRoot, worktreePath: worktreePath, branch: branch)
      throw error
    }
  }

  private func populateWorktree(
    request: HandoffImportRequest,
    repoRoot: String,
    worktreePath: String,
    branch: String,
    commit: String
  ) async throws -> HandoffImportResponse {
    let appliedPatch = try await applyUncommittedPatch(request.handoff.uncommittedPatch, in: worktreePath)
    for file in request.handoff.untrackedFiles {
      try HandoffGit.writeSafeNewFile(
        relativePath: file.relativePath, content: file.content, executable: file.isExecutable, in: worktreePath
      )
    }
    let readyPrompt = SessionHandoffSafety.buildReadyPromptNote(
      summary: request.handoff.summary, destinationBranch: branch, worktreePath: worktreePath,
      note: request.handoff.note
    )
    var notePath: String?
    if request.writeHandoffNoteFile {
      let content = "# Session Handoff\n\n" + readyPrompt + "\n"
      do {
        try HandoffGit.writeSafeNewFile(
          relativePath: "HANDOFF.md", content: Data(content.utf8), executable: false, in: worktreePath
        )
        notePath = URL(fileURLWithPath: worktreePath).appending(path: "HANDOFF.md").path
      } catch SessionHandoffError.conflict {
        // Preserve any existing HANDOFF.md in the repository without failing or rolling back the handoff.
        notePath = nil
      }
    }
    return HandoffImportResponse(
      repoPath: repoRoot,
      worktreePath: worktreePath,
      branch: branch,
      headCommit: commit,
      appliedCommitCount: request.handoff.summary.unpushedCommitCount,
      appliedPatch: appliedPatch,
      appliedUntrackedCount: request.handoff.untrackedFiles.count,
      handoffNotePath: notePath,
      readyPromptNote: readyPrompt,
      importedAt: now()
    )
  }
}
