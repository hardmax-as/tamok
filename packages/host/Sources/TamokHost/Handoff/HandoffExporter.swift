import Foundation
import TamokProtocol

/// Read-only exporter that packages a session or worktree's branch commits, bounded uncommitted diff,
/// and bounded untracked text files for cross-host session handoff.
public struct HandoffExporter: Sendable {
  public struct Limits: Sendable {
    public var maxBundleBytes: Int
    public var maxPatchBytes: Int
    public var maxUntrackedFiles: Int
    public var maxUntrackedFileBytes: Int

    public init(
      maxBundleBytes: Int = SessionHandoffLimits.maxBundleBytes,
      maxPatchBytes: Int = SessionHandoffLimits.maxPatchBytes,
      maxUntrackedFiles: Int = SessionHandoffLimits.maxUntrackedFiles,
      maxUntrackedFileBytes: Int = SessionHandoffLimits.maxUntrackedFileBytes
    ) {
      self.maxBundleBytes = maxBundleBytes
      self.maxPatchBytes = maxPatchBytes
      self.maxUntrackedFiles = maxUntrackedFiles
      self.maxUntrackedFileBytes = maxUntrackedFileBytes
    }
  }

  let runner: any CommandRunner
  let git: String
  let gitEnvironment: [String: String]
  let limits: Limits
  let resolveSessionWorktree: @Sendable (String) async -> String?
  let allowedRoots: @Sendable () async -> [String]
  let audit: AuditLog?
  let now: @Sendable () -> Date

  public init(
    runner: any CommandRunner = ProcessCommandRunner(),
    git: String? = nil,
    hostEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    limits: Limits = Limits(),
    resolveSessionWorktree: @escaping @Sendable (String) async -> String? = { _ in nil },
    allowedRoots: @escaping @Sendable () async -> [String] = { [] },
    audit: AuditLog? = nil,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.runner = runner
    self.git = git ?? HandoffGit.defaultGitExecutable()
    gitEnvironment = HandoffGit.sanitizedEnvironment(from: hostEnvironment)
    self.limits = limits
    self.resolveSessionWorktree = resolveSessionWorktree
    self.allowedRoots = allowedRoots
    self.audit = audit
    self.now = now
  }

  /// Exports a read-only handoff bundle + uncommitted changes from an allowed session or worktree.
  public func export(_ request: HandoffExportRequest, deviceId: String) async throws -> HandoffExportResponse {
    do {
      try SessionHandoffSafety.validateExportRequest(request)
    } catch {
      throw SessionHandoffError.validation(error.message)
    }

    let auditSessionId = request.sessionId ?? ""
    let intentDetail = request.sessionId.map { "session=\($0)" } ?? "worktree-export"
    try await recordExportIntent(deviceId: deviceId, sessionId: auditSessionId, detail: intentDetail)

    do {
      let response = try await performExport(request)
      let summary = response.summary
      let detail = "repo=\(summary.repoName) branch=\(summary.sourceBranch) commits=\(summary.unpushedCommitCount) "
        + "dirty=\(summary.uncommittedFileCount) untracked=\(summary.untrackedFileCount)"
      await recordExportOutcome(
        deviceId: deviceId, sessionId: auditSessionId, byteCount: summary.totalTransferBytes,
        result: "ok", detail: detail
      )
      return response
    } catch let error as SessionHandoffError {
      await recordExportOutcome(
        deviceId: deviceId, sessionId: auditSessionId, byteCount: 0, result: error.auditCode, detail: intentDetail
      )
      throw error
    } catch {
      let wrapped = SessionHandoffError.gitFailed("Handoff export failed unexpectedly.")
      await recordExportOutcome(
        deviceId: deviceId, sessionId: auditSessionId, byteCount: 0, result: wrapped.auditCode, detail: intentDetail
      )
      throw wrapped
    }
  }

  private func recordExportIntent(deviceId: String, sessionId: String, detail: String) async throws {
    guard let audit else { return }
    let entry = AuditEntry(
      time: now(), deviceId: deviceId, sessionId: sessionId,
      kind: .handoffExport, byteCount: 0, result: AuditEntry.requested, detail: detail
    )
    do {
      try await audit.recordIntent(entry)
    } catch {
      throw SessionHandoffError.refused(AuditLog.unavailable.message)
    }
  }

  private func recordExportOutcome(
    deviceId: String, sessionId: String, byteCount: Int, result: String, detail: String
  ) async {
    guard let audit else { return }
    await audit.recordOutcome(AuditEntry(
      time: now(), deviceId: deviceId, sessionId: sessionId,
      kind: .handoffExport, byteCount: byteCount, result: result, detail: detail
    ))
  }

  private func performExport(_ request: HandoffExportRequest) async throws -> HandoffExportResponse {
    let worktreeRoot = try await resolveWorktree(for: request)
    let mainRoot = await HandoffGit.mainRepositoryRoot(
      of: worktreeRoot, runner: runner, git: git, environment: gitEnvironment
    )
    let repoName = String(
      URL(fileURLWithPath: mainRoot).lastPathComponent.prefix(SessionHandoffLimits.maxRepoNameCharacters)
    )

    try await rejectInProgressConflicts(in: worktreeRoot)
    let headCommit = try await readHeadCommit(in: worktreeRoot)
    let branchInfo = try await readBranchInfo(in: worktreeRoot, headCommit: headCommit)
    let remoteURL = await readOriginURL(in: worktreeRoot)
    let (baseCommit, unpushedCount) = await readBaseAndCommitCount(in: worktreeRoot)
    let bundleData = try await createBundle(
      in: worktreeRoot, bundleRef: branchInfo.bundleRef, baseCommit: baseCommit, unpushedCount: unpushedCount
    )
    let (patchData, uncommittedCount) = request.includeUncommitted
      ? try await readUncommittedPatch(in: worktreeRoot)
      : (Data(), 0)
    let untrackedFiles = request.includeUntracked
      ? try await readUntrackedFiles(in: worktreeRoot, existingPatchBytes: patchData.count)
      : []

    let summary = HandoffSummary(
      repoName: repoName.isEmpty ? "repository" : repoName,
      remoteURL: remoteURL,
      sourceBranch: branchInfo.displayBranch,
      headCommit: headCommit,
      baseCommit: baseCommit,
      unpushedCommitCount: unpushedCount,
      uncommittedFileCount: uncommittedCount,
      untrackedFileCount: untrackedFiles.count,
      bundleBytes: bundleData.count,
      patchBytes: patchData.count,
      untrackedBytes: untrackedFiles.reduce(0) { $0 + $1.content.count },
      exportedAt: now()
    )
    return try validatedResponse(HandoffExportResponse(
      summary: summary,
      bundleRef: branchInfo.bundleRef,
      bundleData: bundleData,
      uncommittedPatch: patchData,
      untrackedFiles: untrackedFiles,
      note: SessionHandoffSafety.sanitizeNote(request.note)
    ))
  }

  private func validatedResponse(_ response: HandoffExportResponse) throws -> HandoffExportResponse {
    do {
      try SessionHandoffSafety.validateExportPayload(
        response,
        maxBundleBytes: limits.maxBundleBytes,
        maxPatchBytes: limits.maxPatchBytes,
        maxUntrackedFiles: limits.maxUntrackedFiles,
        maxUntrackedFileBytes: limits.maxUntrackedFileBytes
      )
      return response
    } catch {
      switch error {
      case .bundleTooLarge, .patchTooLarge, .tooManyUntrackedFiles, .untrackedFileTooLarge:
        throw SessionHandoffError.payloadTooLarge(error.message)
      default:
        throw SessionHandoffError.validation(error.message)
      }
    }
  }
}
