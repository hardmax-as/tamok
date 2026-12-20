import Foundation
import TamokProtocol

/// Reads one worktree for the Changes tab (TAM-23): status, ahead/behind, the default branch, an
/// operation in progress, and one file's diff. Read-only git only (`GitCommand.read`).
struct WorktreeReader: Sendable {
  /// Always treated as the default branch, also when `origin/HEAD` names another one.
  static let protectedBranches: Set<String> = ["main", "master"]
  static let operations: [(path: String, name: String)] = [
    ("MERGE_HEAD", "merge"), ("rebase-merge", "rebase"), ("rebase-apply", "rebase"),
    ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"),
  ]

  let git: GitCommand

  func status() async throws -> GitStatusParser.Status {
    let result = try await git.read(
      ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"],
      maxBytes: 4 * 1024 * 1024,
      allowTruncation: true
    )
    return GitStatusParser.parse(result.stdout)
  }

  /// Everything but the session id and the pull request.
  func changes(sessionId: String, now: Date) async throws -> WorktreeChanges {
    let status = try await status()
    async let counts = numstat(unborn: status.unborn)
    async let defaultRef = defaultBranchRef()
    async let operation = operationInProgress()
    async let head = latestCommit(unborn: status.unborn)
    var files = status.files
    let numbers = await counts
    for index in files.indices {
      if let (added, removed) = numbers[files[index].path] {
        files[index].additions = added
        files[index].deletions = removed
      }
      if index < WireLimits.maxChangedFiles {
        files[index].version = FileVersion.stamp(root: git.root, path: files[index].path)
      }
    }
    let upstream = status.upstream.map { ref in
      BranchComparison(ref: ref, ahead: status.ahead ?? 0, behind: status.behind ?? 0)
    }
    let base = await defaultRef
    let isDefault = status.head.map { Self.protectedBranches.contains($0) || $0 == base?.name } ?? false
    var comparison: BranchComparison?
    if let base, !isDefault, !status.unborn {
      comparison = await compare(base.ref)
    }
    return await WorktreeChanges(
      sessionId: sessionId,
      branch: status.head,
      upstream: upstream,
      defaultBranch: comparison,
      isDefaultBranch: isDefault,
      conflicted: files.contains { $0.status == .conflicted },
      operation: operation,
      files: Array(files.prefix(WireLimits.maxChangedFiles)),
      totalFiles: files.count,
      head: head,
      capturedAt: now
    )
  }

  /// The branch's latest commit: its abbreviated name and subject. Nil on an unborn branch or when git fails.
  func latestCommit(unborn: Bool) async -> CommitSummary? {
    guard !unborn, let result = try? await git.read(["log", "-1", "--no-show-signature", "--format=%h%x00%s"]) else {
      return nil
    }
    let fields = result.stdoutString.trimmingCharacters(in: .newlines).split(separator: "\0", maxSplits: 1)
    guard let hash = fields.first, hash.allSatisfy(\.isHexDigit), !hash.isEmpty else { return nil }
    let subject = fields.count > 1 ? String(fields[1]) : ""
    return CommitSummary(hash: String(hash), subject: WireLimits.truncate(subject, to: WireLimits.maxPreviewCharacters))
  }

  private func numstat(unborn: Bool) async -> [String: (Int, Int)] {
    guard !unborn,
          let result = try? await git.read(["diff", "HEAD", "--numstat", "-z", "-M", "--no-ext-diff", "--no-textconv"])
    else { return [:] }
    return GitStatusParser.numstat(result.stdout)
  }

  /// The default branch's name and the ref to compare with: `origin/HEAD` when set, else main or master
  /// (remote first).
  func defaultBranchRef() async -> (name: String, ref: String)? {
    if let result = try? await git.read(["symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD"]) {
      let ref = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
      if ref.hasPrefix("origin/"), !ref.contains(" ") {
        return (String(ref.dropFirst("origin/".count)), ref)
      }
    }
    let candidates = ["refs/remotes/origin/main", "refs/remotes/origin/master", "refs/heads/main", "refs/heads/master"]
    guard let result = try? await git.read(["for-each-ref", "--format=%(refname)"] + candidates) else { return nil }
    let existing = Set(result.stdoutString.split(separator: "\n").map(String.init))
    guard let full = candidates.first(where: existing.contains) else { return nil }
    let short = full.replacingOccurrences(of: "refs/remotes/", with: "")
      .replacingOccurrences(of: "refs/heads/", with: "")
    return ((short as NSString).lastPathComponent, short)
  }

  private func compare(_ ref: String) async -> BranchComparison? {
    guard let result = try? await git.read(["rev-list", "--left-right", "--count", "\(ref)...HEAD"]) else { return nil }
    let numbers = result.stdoutString.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
    guard numbers.count == 2 else { return nil }
    return BranchComparison(ref: ref, ahead: numbers[1], behind: numbers[0])
  }

  /// A merge, rebase, cherry-pick or revert the user has not finished, from the files git keeps for it.
  func operationInProgress() async -> String? {
    let arguments = Self.operations.flatMap { ["--git-path", $0.path] }
    guard let result = try? await git.read(["rev-parse"] + arguments) else { return nil }
    let paths = result.stdoutString.split(separator: "\n").map(String.init)
    for (path, operation) in zip(paths, Self.operations) {
      let absolute = path.hasPrefix("/") ? path : (git.root as NSString).appendingPathComponent(path)
      if FileManager.default.fileExists(atPath: absolute) {
        return operation.name
      }
    }
    return nil
  }

  /// One listed file's diff against HEAD (index and work tree together); untracked files against /dev/null.
  func diff(of file: ChangedFile, unborn: Bool) async throws -> GitDiffParser.Result {
    let common = ["--no-color", "--no-ext-diff", "--no-textconv"]
    let result: CommandResult
    if file.status == .untracked || unborn {
      // --no-index exits 1 when the files differ.
      result = try await git.read(
        ["diff", "--no-index"] + common + ["--", "/dev/null", file.path],
        maxBytes: 2 * 1024 * 1024,
        accept: [0, 1],
        allowTruncation: true
      )
    } else {
      let paths = [file.originalPath, file.path].compactMap(\.self)
      result = try await git.read(
        ["diff", "HEAD", "-M"] + common + ["--"] + paths,
        maxBytes: 2 * 1024 * 1024,
        allowTruncation: true
      )
    }
    var parsed = GitDiffParser.parse(result.stdoutString)
    parsed.truncated = parsed.truncated || result.truncated
    return parsed
  }
}
