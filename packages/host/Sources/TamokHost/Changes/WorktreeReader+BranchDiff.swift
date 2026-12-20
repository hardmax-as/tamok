import Foundation
import TamokProtocol

/// The Changes tab's "Whole PR" view (TAM-54): `git diff <merge-base>..HEAD` against the pull request's base,
/// else the default branch. Read-only git only (`GitCommand.read`), in the worktree root, capped like a file's
/// diff: `WireLimits.maxChangedFiles` files and `WireLimits.maxDiffLines` lines over all files.
extension WorktreeReader {
  static let diffSafety = ["--no-color", "--no-ext-diff", "--no-textconv"]

  func branchDiff(
    sessionId: String,
    status: GitStatusParser.Status,
    pullRequestBase: String?,
    now: Date
  ) async throws -> BranchDiff {
    guard !status.unborn else { throw WorktreeWriter.refused("This branch has no commits yet.") }
    let defaultRef = await defaultBranchRef()
    if let head = status.head, Self.protectedBranches.contains(head) || head == defaultRef?.name {
      throw WorktreeWriter.refused("This is the default branch: there is no pull request to compare it with.")
    }
    guard let base = await branchBase(pullRequestBase: pullRequestBase, defaultRef: defaultRef) else {
      throw WorktreeWriter.refused("There is no base branch to compare with: no pull request base, main or master.")
    }
    let mergeBase = try await mergeBase(base.ref)
    let range = "\(mergeBase)..HEAD"
    async let commits = commitCount(range)
    async let names = git.read(
      ["diff", "--name-status", "-z", "-M"] + Self.diffSafety + [range, "--"],
      maxBytes: 1024 * 1024,
      allowTruncation: true
    )
    async let counts = git.read(["diff", "--numstat", "-z", "-M"] + Self.diffSafety + [range, "--"])
    async let patch = git.read(
      ["diff", "-M"] + Self.diffSafety + [range, "--"],
      maxBytes: 4 * 1024 * 1024,
      allowTruncation: true
    )
    let listed = try await names
    let numbers = await (try? counts).map { GitStatusParser.numstat($0.stdout) } ?? [:]
    var files = BranchDiffParser.nameStatus(listed.stdout)
    for index in files.indices {
      if let (added, removed) = numbers[files[index].path] {
        files[index].additions = added
        files[index].deletions = removed
      }
    }
    let text = try await patch
    var diff = await BranchDiff(
      sessionId: sessionId,
      branch: status.head,
      baseRef: base.display,
      mergeBase: String(mergeBase.prefix(12)),
      commits: commits,
      files: [],
      totalFiles: files.count,
      truncated: listed.truncated || text.truncated || files.count > WireLimits.maxChangedFiles,
      capturedAt: now
    )
    Self.fill(&diff, files: files.prefix(WireLimits.maxChangedFiles), sections: BranchDiffParser.sections(
      text.stdoutString
    ))
    return diff
  }

  /// Each file gets its own section of the patch (same diff, same order), until the line budget runs out.
  private static func fill(_ diff: inout BranchDiff, files: ArraySlice<ChangedFile>, sections: [String]) {
    var budget = WireLimits.maxDiffLines
    for (index, file) in files.enumerated() {
      guard index < sections.count, budget > 0 else {
        // Out of budget, or the patch was cut before this file.
        diff.truncated = diff.truncated || budget == 0
        diff.files.append(BranchDiffFile(file: file, lines: []))
        continue
      }
      let parsed = GitDiffParser.parse(sections[index], maxLines: budget)
      budget -= parsed.lines.count
      diff.truncated = diff.truncated || parsed.truncated
      diff.files.append(BranchDiffFile(file: file, lines: parsed.binary ? [] : parsed.lines, binary: parsed.binary))
    }
  }

  /// The pull request's base when it is a plain branch name that exists (on origin first), else the default
  /// branch. `ref` is the full ref name git gets, `display` what the app shows.
  func branchBase(
    pullRequestBase: String?,
    defaultRef: (name: String, ref: String)?
  ) async -> (display: String, ref: String)? {
    if let name = pullRequestBase, BranchDiffParser.isPlainBranchName(name) {
      for (ref, display) in [("refs/remotes/origin/\(name)", "origin/\(name)"), ("refs/heads/\(name)", name)] {
        guard await exists(ref) else { continue }
        return (display, ref)
      }
    }
    guard let defaultRef else { return nil }
    let full = defaultRef.ref.hasPrefix("origin/") ? "refs/remotes/\(defaultRef.ref)" : "refs/heads/\(defaultRef.ref)"
    return (defaultRef.ref, full)
  }

  private func exists(_ ref: String) async -> Bool {
    await (try? git.read(["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"])) != nil
  }

  /// The full commit id where the branch left `ref`; refused when they share no history.
  private func mergeBase(_ ref: String) async throws -> String {
    let result: CommandResult
    do {
      result = try await git.read(["merge-base", ref, "HEAD"])
    } catch GitCommand.Failure.failed {
      throw WorktreeWriter.refused("This branch shares no history with its base.")
    }
    let sha = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard [40, 64].contains(sha.count), sha.allSatisfy(\.isHexDigit) else {
      throw WorktreeWriter.refused("git did not name a merge base.")
    }
    return sha
  }

  private func commitCount(_ range: String) async -> Int {
    guard let result = try? await git.read(["rev-list", "--count", range]) else { return 0 }
    return Int(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
  }
}
