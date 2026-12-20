import Foundation

// MARK: - Cross-Host Session Handoff

/// Strict size and count caps for cross-host session handoff transfers.
public enum SessionHandoffLimits {
  public static let currentVersion = 1
  public static let maxBundleBytes = 10 * 1024 * 1024
  public static let maxPatchBytes = 2 * 1024 * 1024
  public static let maxUntrackedFiles = 64
  public static let maxUntrackedFileBytes = 256 * 1024
  public static let maxNoteCharacters = 4000
  public static let maxBranchBytes = 120
  public static let maxPathCharacters = 1024
  public static let maxRemoteURLCharacters = 512
  public static let maxRepoNameCharacters = 128
  /// Accommodates base64-encoded 10 MiB bundle + 2 MiB uncommitted changes + JSON envelope.
  public static let maxRequestBodyBytes = 18 * 1024 * 1024
  public static let maxResponseBodyBytes = 18 * 1024 * 1024
  public static let defaultBranchPrefix = "handoff/"
}

/// One untracked text file carried alongside a handoff patch.
public struct HandoffUntrackedFile: Codable, Equatable, Hashable, Sendable {
  public var relativePath: String
  public var content: Data
  public var isExecutable: Bool

  public init(relativePath: String, content: Data, isExecutable: Bool = false) {
    self.relativePath = relativePath
    self.content = content
    self.isExecutable = isExecutable
  }
}

/// Request sent to `POST /v1/handoff/export` on the source host (read-only).
public struct HandoffExportRequest: Codable, Equatable, Hashable, Sendable {
  public var version: Int
  /// Active session on the source host whose worktree will be exported.
  public var sessionId: String?
  /// Cataloged repository or worktree path when exporting directly without an active session.
  public var worktreePath: String?
  public var includeUncommitted: Bool
  public var includeUntracked: Bool
  /// Optional user note carried with the handoff (sanitized and capped).
  public var note: String?

  public init(
    version: Int = SessionHandoffLimits.currentVersion,
    sessionId: String? = nil,
    worktreePath: String? = nil,
    includeUncommitted: Bool = true,
    includeUntracked: Bool = true,
    note: String? = nil
  ) {
    self.version = version
    self.sessionId = sessionId
    self.worktreePath = worktreePath
    self.includeUncommitted = includeUncommitted
    self.includeUntracked = includeUntracked
    self.note = note
  }
}

/// Metadata shown to the user before confirming the handoff transfer.
public struct HandoffSummary: Codable, Equatable, Hashable, Sendable {
  public var repoName: String
  public var remoteURL: String?
  public var sourceBranch: String
  public var headCommit: String
  public var baseCommit: String?
  public var unpushedCommitCount: Int
  public var uncommittedFileCount: Int
  public var untrackedFileCount: Int
  public var bundleBytes: Int
  public var patchBytes: Int
  public var untrackedBytes: Int
  public var exportedAt: Date

  public init(
    repoName: String,
    remoteURL: String? = nil,
    sourceBranch: String,
    headCommit: String,
    baseCommit: String? = nil,
    unpushedCommitCount: Int,
    uncommittedFileCount: Int,
    untrackedFileCount: Int,
    bundleBytes: Int,
    patchBytes: Int,
    untrackedBytes: Int,
    exportedAt: Date
  ) {
    self.repoName = repoName
    self.remoteURL = remoteURL
    self.sourceBranch = sourceBranch
    self.headCommit = headCommit
    self.baseCommit = baseCommit
    self.unpushedCommitCount = unpushedCommitCount
    self.uncommittedFileCount = uncommittedFileCount
    self.untrackedFileCount = untrackedFileCount
    self.bundleBytes = bundleBytes
    self.patchBytes = patchBytes
    self.untrackedBytes = untrackedBytes
    self.exportedAt = exportedAt
  }

  public var totalUncommittedFiles: Int {
    uncommittedFileCount + untrackedFileCount
  }

  public var totalTransferBytes: Int {
    bundleBytes + patchBytes + untrackedBytes
  }
}

/// Exported repository state returned by `POST /v1/handoff/export`.
public struct HandoffExportResponse: Codable, Equatable, Hashable, Sendable {
  public var version: Int
  public var summary: HandoffSummary
  /// Ref stored inside `bundleData` (for example `refs/heads/feat/login` or `HEAD`).
  public var bundleRef: String
  public var bundleData: Data
  public var uncommittedPatch: Data
  public var untrackedFiles: [HandoffUntrackedFile]
  public var note: String?

  public init(
    version: Int = SessionHandoffLimits.currentVersion,
    summary: HandoffSummary,
    bundleRef: String,
    bundleData: Data,
    uncommittedPatch: Data = Data(),
    untrackedFiles: [HandoffUntrackedFile] = [],
    note: String? = nil
  ) {
    self.version = version
    self.summary = summary
    self.bundleRef = bundleRef
    self.bundleData = bundleData
    self.uncommittedPatch = uncommittedPatch
    self.untrackedFiles = untrackedFiles
    self.note = note
  }
}

/// Explicit user-confirmed request sent to `POST /v1/handoff/import` on the destination host.
public struct HandoffImportRequest: Codable, Equatable, Hashable, Sendable {
  public var version: Int
  /// Target repository root on the destination host (must be inside the host's allowed catalog).
  public var targetRepoPath: String
  /// Optional explicit new branch name (must start with `handoff/`). Nil generates `handoff/<slug>-<timestamp>`.
  public var branchName: String?
  public var handoff: HandoffExportResponse
  /// When true, writes `HANDOFF.md` in the new worktree if absent without staging it in the git index.
  public var writeHandoffNoteFile: Bool

  public init(
    version: Int = SessionHandoffLimits.currentVersion,
    targetRepoPath: String,
    branchName: String? = nil,
    handoff: HandoffExportResponse,
    writeHandoffNoteFile: Bool = false
  ) {
    self.version = version
    self.targetRepoPath = targetRepoPath
    self.branchName = branchName
    self.handoff = handoff
    self.writeHandoffNoteFile = writeHandoffNoteFile
  }
}

/// Result returned by `POST /v1/handoff/import` after creating an isolated worktree and branch.
public struct HandoffImportResponse: Codable, Equatable, Hashable, Sendable {
  public var version: Int
  public var repoPath: String
  public var worktreePath: String
  public var branch: String
  public var headCommit: String
  public var appliedCommitCount: Int
  public var appliedPatch: Bool
  public var appliedUntrackedCount: Int
  public var handoffNotePath: String?
  /// Ready-to-use prompt context for starting a new session on the destination host.
  public var readyPromptNote: String
  public var importedAt: Date

  public init(
    version: Int = SessionHandoffLimits.currentVersion,
    repoPath: String,
    worktreePath: String,
    branch: String,
    headCommit: String,
    appliedCommitCount: Int,
    appliedPatch: Bool,
    appliedUntrackedCount: Int,
    handoffNotePath: String? = nil,
    readyPromptNote: String,
    importedAt: Date
  ) {
    self.version = version
    self.repoPath = repoPath
    self.worktreePath = worktreePath
    self.branch = branch
    self.headCommit = headCommit
    self.appliedCommitCount = appliedCommitCount
    self.appliedPatch = appliedPatch
    self.appliedUntrackedCount = appliedUntrackedCount
    self.handoffNotePath = handoffNotePath
    self.readyPromptNote = readyPromptNote
    self.importedAt = importedAt
  }
}
