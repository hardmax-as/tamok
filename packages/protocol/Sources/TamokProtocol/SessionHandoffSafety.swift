import Foundation

/// Validation failures for cross-host session handoff requests and payloads.
public enum SessionHandoffValidationError: Error, Equatable, Sendable {
  case unsupportedVersion(Int)
  case missingExportTarget
  case invalidRepoPath
  case invalidBranchName
  case invalidBundleRef
  case invalidCommitSHA
  case invalidSummaryField(String)
  case emptyBundle
  case bundleTooLarge(actual: Int, limit: Int)
  case patchTooLarge(actual: Int, limit: Int)
  case tooManyUntrackedFiles(actual: Int, limit: Int)
  case untrackedFileTooLarge(path: String, actual: Int, limit: Int)
  case unsafePath(String)
  case binaryContentNotSupported(String)
  case noteTooLong(limit: Int)
  case duplicateUntrackedPath(String)

  public var message: String {
    switch self {
    case let .unsupportedVersion(version):
      "Unsupported handoff protocol version (\(version))."
    case .missingExportTarget:
      "Specify either a session ID or a worktree path to export."
    case .invalidRepoPath:
      "Target repository path must be an absolute path without traversal segments."
    case .invalidBranchName:
      "Handoff branch names must start with handoff/ and contain only safe ref characters."
    case .invalidBundleRef:
      "Handoff bundle reference is invalid."
    case .invalidCommitSHA:
      "Handoff commit hash is invalid."
    case let .invalidSummaryField(field):
      "Handoff summary field \(field) is invalid or exceeds safety bounds."
    case .emptyBundle:
      "Handoff bundle is empty."
    case let .bundleTooLarge(actual, limit):
      "Git bundle (\(actual) bytes) exceeds the \(limit)-byte handoff limit."
    case let .patchTooLarge(actual, limit):
      "Uncommitted changes (\(actual) bytes) exceed the \(limit)-byte handoff limit."
    case let .tooManyUntrackedFiles(actual, limit):
      "Too many untracked files (\(actual)); handoff supports at most \(limit)."
    case let .untrackedFileTooLarge(path, actual, limit):
      "Untracked file \(WireLimits.truncate(path, to: 80)) (\(actual) bytes) exceeds the \(limit)-byte limit."
    case let .unsafePath(path):
      "Refused unsafe path in handoff payload: \(WireLimits.truncate(path, to: 80))."
    case let .binaryContentNotSupported(detail):
      "Binary or non-UTF-8 uncommitted content is not supported in handoff (\(WireLimits.truncate(detail, to: 80)))."
    case let .noteTooLong(limit):
      "Handoff note exceeds the \(limit)-character limit."
    case let .duplicateUntrackedPath(path):
      "Duplicate untracked file path in handoff payload: \(WireLimits.truncate(path, to: 80))."
    }
  }
}

/// Pure, cross-platform validation rules for cross-host session handoff requests and payloads.
public enum SessionHandoffSafety {
  private static let forbiddenBranches: Set<String> = ["main", "master", "HEAD"]
  private static let maxBinaryProbeBytes = 8192

  /// Validates an export request before the source host reads git state.
  public static func validateExportRequest(_ request: HandoffExportRequest) throws(SessionHandoffValidationError) {
    guard request.version == SessionHandoffLimits.currentVersion else {
      throw .unsupportedVersion(request.version)
    }
    let hasSession = !(request.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    let hasPath = !(request.worktreePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    guard hasSession || hasPath else {
      throw .missingExportTarget
    }
    if let path = request.worktreePath, !path.isEmpty, !isSafeRepoPath(path) {
      throw .invalidRepoPath
    }
    if let note = request.note, note.count > SessionHandoffLimits.maxNoteCharacters {
      throw .noteTooLong(limit: SessionHandoffLimits.maxNoteCharacters)
    }
  }

  /// Validates an export payload's bounds, refs, paths, and text-only invariants.
  public static func validateExportPayload(
    _ payload: HandoffExportResponse,
    maxBundleBytes: Int = SessionHandoffLimits.maxBundleBytes,
    maxPatchBytes: Int = SessionHandoffLimits.maxPatchBytes,
    maxUntrackedFiles: Int = SessionHandoffLimits.maxUntrackedFiles,
    maxUntrackedFileBytes: Int = SessionHandoffLimits.maxUntrackedFileBytes
  ) throws(SessionHandoffValidationError) {
    try validateBundleMetadata(payload, maxBundleBytes: maxBundleBytes)
    if payload.uncommittedPatch.count > maxPatchBytes {
      throw .patchTooLarge(actual: payload.uncommittedPatch.count, limit: maxPatchBytes)
    }
    if !payload.uncommittedPatch.isEmpty {
      try validateUnifiedPatch(payload.uncommittedPatch)
    }
    let untrackedBytes = try validateUntrackedFiles(
      payload.untrackedFiles,
      maxFiles: maxUntrackedFiles,
      maxFileBytes: maxUntrackedFileBytes
    )
    let totalUncommitted = payload.uncommittedPatch.count + untrackedBytes
    if totalUncommitted > maxPatchBytes {
      throw .patchTooLarge(actual: totalUncommitted, limit: maxPatchBytes)
    }
    if let note = payload.note, note.count > SessionHandoffLimits.maxNoteCharacters {
      throw .noteTooLong(limit: SessionHandoffLimits.maxNoteCharacters)
    }
  }

  /// Validates an import request before touching git or disk on the destination host.
  public static func validateImportRequest(
    _ request: HandoffImportRequest,
    maxBundleBytes: Int = SessionHandoffLimits.maxBundleBytes,
    maxPatchBytes: Int = SessionHandoffLimits.maxPatchBytes
  ) throws(SessionHandoffValidationError) {
    guard request.version == SessionHandoffLimits.currentVersion else {
      throw .unsupportedVersion(request.version)
    }
    guard isSafeRepoPath(request.targetRepoPath) else {
      throw .invalidRepoPath
    }
    if let branchName = request.branchName, !isSafeHandoffBranch(branchName) {
      throw .invalidBranchName
    }
    try validateExportPayload(
      request.handoff,
      maxBundleBytes: maxBundleBytes,
      maxPatchBytes: maxPatchBytes
    )
  }

  /// Absolute path without traversal segments, NUL bytes, or ASCII control characters.
  public static func isSafeRepoPath(_ path: String) -> Bool {
    guard path.hasPrefix("/"), !path.isEmpty, path.utf8.count <= SessionHandoffLimits.maxPathCharacters,
          !hasControlCharacters(path)
    else { return false }
    let segments = path.split(separator: "/", omittingEmptySubsequences: false)
    return !segments.contains(where: { $0 == "." || $0 == ".." })
  }

  /// Relative path strictly inside the worktree root: no leading `/`, no `..`/`.`/empty segments,
  /// no `.git` path component, and no control characters.
  public static func isSafeRelativePath(_ path: String) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/"),
          path.utf8.count <= SessionHandoffLimits.maxPathCharacters,
          !hasControlCharacters(path)
    else { return false }
    let segments = path.split(separator: "/", omittingEmptySubsequences: false)
    return !segments.contains { segment in
      segment.isEmpty || segment == "." || segment == ".." || segment.lowercased() == ".git"
    }
  }

  /// Verifies that a destination branch name is isolated under `handoff/` and never targets `main`/`master`/`HEAD`.
  public static func isSafeHandoffBranch(_ branch: String) -> Bool {
    guard branch.hasPrefix(SessionHandoffLimits.defaultBranchPrefix),
          branch.utf8.count > SessionHandoffLimits.defaultBranchPrefix.count,
          branch.utf8.count <= SessionHandoffLimits.maxBranchBytes,
          !forbiddenBranches.contains(branch),
          !branch.contains(".."), !branch.contains("@{"), !branch.contains("//"),
          !branch.hasSuffix("/"), !branch.hasSuffix("."), !branch.hasSuffix(".lock"),
          branch.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\/-]*/) != nil
    else { return false }
    let rest = String(branch.dropFirst(SessionHandoffLimits.defaultBranchPrefix.count))
    guard !rest.hasPrefix("-"), !rest.hasPrefix(".") else { return false }
    let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
    return !parts.contains { $0.isEmpty || $0 == "." || $0 == ".." || $0.hasPrefix(".") }
  }

  /// Verifies that the bundle ref is either `HEAD` or a safe `refs/heads/<branch>` ref.
  public static func isSafeBundleRef(_ ref: String) -> Bool {
    if ref == "HEAD" {
      return true
    }
    guard ref.hasPrefix("refs/heads/"),
          ref.utf8.count <= SessionHandoffLimits.maxBranchBytes + 11,
          !ref.contains(".."), !ref.contains("@{"), !ref.contains("//"),
          !ref.hasSuffix("/"), !ref.hasSuffix("."), !ref.hasSuffix(".lock"),
          ref.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\/-]*/) != nil
    else { return false }
    return true
  }

  /// Full 40-char (SHA-1) or 64-char (SHA-256) lowercase hex git commit hash.
  public static func isValidCommitSHA(_ sha: String) -> Bool {
    guard sha.count == 40 || sha.count == 64 else { return false }
    return sha.unicodeScalars.allSatisfy { scalar in
      (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x61 && scalar.value <= 0x66)
    }
  }

  /// Returns true when bytes contain a NUL byte or are not valid UTF-8.
  public static func looksBinary(_ data: Data) -> Bool {
    if data.isEmpty {
      return false
    }
    if data.prefix(maxBinaryProbeBytes).contains(0) {
      return true
    }
    return String(bytes: data, encoding: .utf8) == nil
  }

  static func hasControlCharacters(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  private static func validateBundleMetadata(
    _ payload: HandoffExportResponse,
    maxBundleBytes: Int
  ) throws(SessionHandoffValidationError) {
    guard payload.version == SessionHandoffLimits.currentVersion else {
      throw .unsupportedVersion(payload.version)
    }
    try validateSummaryFields(payload.summary)
    guard isSafeBundleRef(payload.bundleRef) else {
      throw .invalidBundleRef
    }
    if payload.bundleData.isEmpty, payload.summary.unpushedCommitCount > 0 {
      throw .emptyBundle
    }
    if payload.bundleData.count > maxBundleBytes {
      throw .bundleTooLarge(actual: payload.bundleData.count, limit: maxBundleBytes)
    }
  }

  private static func validateSummaryFields(_ summary: HandoffSummary) throws(SessionHandoffValidationError) {
    guard isValidCommitSHA(summary.headCommit) else {
      throw .invalidCommitSHA
    }
    if let base = summary.baseCommit, !base.isEmpty, !isValidCommitSHA(base) {
      throw .invalidCommitSHA
    }
    guard !summary.repoName.isEmpty,
          summary.repoName.count <= SessionHandoffLimits.maxRepoNameCharacters,
          !hasControlCharacters(summary.repoName)
    else { throw .invalidSummaryField("repoName") }
    guard !summary.sourceBranch.isEmpty,
          summary.sourceBranch.utf8.count <= SessionHandoffLimits.maxBranchBytes,
          !hasControlCharacters(summary.sourceBranch)
    else { throw .invalidSummaryField("sourceBranch") }
    if let remote = summary.remoteURL,
       remote.count > SessionHandoffLimits.maxRemoteURLCharacters || hasControlCharacters(remote)
    {
      throw .invalidSummaryField("remoteURL")
    }
    guard summary.unpushedCommitCount >= 0, summary.uncommittedFileCount >= 0, summary.untrackedFileCount >= 0,
          summary.bundleBytes >= 0, summary.patchBytes >= 0, summary.untrackedBytes >= 0
    else { throw .invalidSummaryField("counts") }
  }

  private static func validateUntrackedFiles(
    _ files: [HandoffUntrackedFile],
    maxFiles: Int,
    maxFileBytes: Int
  ) throws(SessionHandoffValidationError) -> Int {
    if files.count > maxFiles {
      throw .tooManyUntrackedFiles(actual: files.count, limit: maxFiles)
    }
    var seenPaths = Set<String>()
    var totalBytes = 0
    for file in files {
      guard isSafeRelativePath(file.relativePath) else {
        throw .unsafePath(file.relativePath)
      }
      guard seenPaths.insert(file.relativePath).inserted else {
        throw .duplicateUntrackedPath(file.relativePath)
      }
      if file.content.count > maxFileBytes {
        throw .untrackedFileTooLarge(path: file.relativePath, actual: file.content.count, limit: maxFileBytes)
      }
      if looksBinary(file.content) {
        throw .binaryContentNotSupported(file.relativePath)
      }
      totalBytes += file.content.count
    }
    return totalBytes
  }
}
