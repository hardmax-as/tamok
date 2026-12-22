import Foundation
import TamokProtocol

/// The commit box's writes (TAM-23): commit exactly the ticked files as the user saw them, and push without
/// force. Runs only because a paired client tapped Commit or Push; the caller (`ClientConnection.write`) gates and
/// audits it.
///
/// Both refuse while the worktree has conflicts or a merge/rebase/cherry-pick/revert is in progress, on a
/// detached HEAD, and on the default branch unless the app's second confirmation came with the request.
struct WorktreeWriter: Sendable {
  let reader: WorktreeReader

  var git: GitCommand {
    reader.git
  }

  static func refused(_ message: String) -> WireError {
    WireError(code: .refused, message: message)
  }

  /// One ticked file and the version of it the user saw; nil from an app that predates versions.
  struct Ticked: Equatable, Sendable {
    var path: String
    var version: String?
  }

  /// Commits exactly the ticked files, each of which the latest status lists, as they are in the work tree, like
  /// `git commit --only`: through a temporary index made from HEAD, so other staged changes stay staged and are not
  /// committed. A file with a version is committed only while the work tree still holds that version, checked
  /// before staging and again after it, so the commit holds what the user saw. Afterwards the real index takes the
  /// committed content for those paths. Hooks, filters and signing run as the user set them.
  func commit(message: String, files ticked: [Ticked], confirmDefaultBranch: Bool) async throws {
    let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { throw Self.refused("Write a commit message first.") }
    guard message.count <= WireLimits.maxCommitMessageCharacters else {
      let limit = WireLimits.maxCommitMessageCharacters
      throw WireError(code: .tooLarge, message: "The message is longer than \(limit) characters")
    }
    let paths = ticked.map(\.path)
    guard !paths.isEmpty else { throw Self.refused("Tick at least one file to commit.") }
    guard paths.count <= WireLimits.maxChangedFiles, Set(paths).count == paths.count,
          paths.allSatisfy(ChangesPath.isSafe)
    else { throw Self.refused("The file list is not valid.") }
    let status = try await checkedStatus(confirmDefaultBranch: confirmDefaultBranch, verb: "commit to")
    guard let branch = status.head else { throw Self.refused("Not on a branch.") }
    let listed = Dictionary(status.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    var files: [ChangedFile] = []
    for path in paths {
      guard let file = listed[path] else {
        throw Self.refused("\(WireLimits.truncate(path, to: 80)) has no changes any more. Refresh and try again.")
      }
      files.append(file)
    }
    try checkVersions(ticked)
    let pathspec = files.flatMap { [$0.originalPath, $0.path].compactMap(\.self) }
    let index = FileManager.default.temporaryDirectory.appending(path: "tamok-commit-\(UUID().uuidString).index")
    defer {
      try? FileManager.default.removeItem(at: index)
      try? FileManager.default.removeItem(at: index.appendingPathExtension("lock"))
    }
    let staging = git.with(environment: ["GIT_INDEX_FILE": index.path])
    let base = status.unborn ? ["read-tree", "--empty"] : ["read-tree", "HEAD"]
    try await run(base, in: staging, failure: "git could not prepare the commit.")
    try await run(["add", "-A", "--"] + pathspec, in: staging, failure: "git could not add the files.")
    try checkVersions(ticked)
    try await commitStaged(staging, branch: branch, message: message, pathspec: pathspec, index: index)
    _ = try? await git.write(["reset", "-q", "--"] + pathspec)
  }

  /// A partial commit starts from Git's current parent and Git checks that parent again when publishing the ref.
  /// It also rereads the selected paths. Compare its actual index to the reviewed tree inside the commit,
  /// after Git has prepared the partial index and before it signs or publishes anything.
  private func commitStaged(_ staging: GitCommand, branch: String, message: String, pathspec: [String], index: URL)
    async throws
  {
    let tree = try await run(["write-tree"], in: staging, failure: "git could not prepare the commit.")
      .stdoutString.trimmingCharacters(in: .newlines)
    let refused = index.appendingPathExtension("refused")
    defer { try? FileManager.default.removeItem(at: refused) }
    let hook = index.deletingPathExtension().lastPathComponent
    let settings = [
      "-c",
      "hook.\(hook).event=reference-transaction",
      "-c",
      "hook.\(hook).command=\(Self.verifyCommitBranch)",
    ]
    let command = staging.with(environment: [
      "GIT_EDITOR": Self.verifyCommitTree,
      "TAMOK_COMMIT_GIT": git.git,
      "TAMOK_COMMIT_TREE": tree,
      "TAMOK_COMMIT_BRANCH": "refs/heads/\(branch)",
      "TAMOK_COMMIT_HOOK": hook,
      "TAMOK_COMMIT_REFUSAL": refused.path,
    ])
    // --edit enables the verifier. Preserve the message cleanup that -F would use without an editor.
    let cleanup = await config("commit.cleanup") ?? "default"
    let arguments = [
      "commit",
      "--only",
      "--edit",
      "--no-status",
      "--cleanup=\(cleanup == "default" ? "whitespace" : cleanup)",
      "-F",
      "-",
      "--",
    ] + pathspec
    do {
      _ = try await command.write(settings + arguments, stdin: Data(message.utf8))
    } catch {
      if let reason = try? String(contentsOf: refused, encoding: .utf8) {
        if reason == "unsupported\n" {
          throw Self.refused("This Git installation cannot verify the destination branch. Commit on the Mac.")
        }
        throw Self.refused("The branch or the selected files changed during the commit. Refresh and try again.")
      }
      throw Self.describe(error, fallback: "git commit failed: a hook or signing may have refused it. Check the Mac.")
    }
  }

  /// Git supplies its partial index to the editor through GIT_INDEX_FILE. All variable values remain shell data.
  static let verifyCommitTree = #"""
  /bin/sh -c '
    if ! "$TAMOK_COMMIT_GIT" hook list reference-transaction | /usr/bin/grep -Fxq "$TAMOK_COMMIT_HOOK"; then
      echo unsupported > "$TAMOK_COMMIT_REFUSAL"
      exit 1
    fi
    actual=$("$TAMOK_COMMIT_GIT" write-tree) || exit 1
    test "$actual" = "$TAMOK_COMMIT_TREE" && exit 0
    : > "$TAMOK_COMMIT_REFUSAL"
    exit 1
  '
  """#

  /// During "prepared" Git reports the resolved branch it has locked. A checkout after the editor therefore
  /// cannot redirect this write to a second branch at the same commit. Ordinary configured hooks still run.
  static let verifyCommitBranch = #"""
  /bin/sh -c '
    test "$1" = prepared || exit 0
    while read -r old new ref; do
      case "$ref" in
        HEAD|refs/heads/*)
          test "$ref" = "$TAMOK_COMMIT_BRANCH" && continue
          : > "$TAMOK_COMMIT_REFUSAL"
          exit 1 ;;
      esac
    done
  ' guard
  """#

  /// Refuses when a ticked file no longer has the version the user saw.
  private func checkVersions(_ ticked: [Ticked]) throws {
    for file in ticked {
      guard let version = file.version else { continue }
      guard FileVersion.stamp(root: git.root, path: file.path) == version else {
        let name = WireLimits.truncate(file.path, to: 80)
        throw Self.refused("\(name) changed since you saw it. Look at it again, then commit.")
      }
    }
  }

  /// Pushes the current branch to its upstream, or to a new branch of the same name on origin (setting the
  /// upstream). The refspec never has "+" and the push never has `--force`, so it can only fast-forward.
  func push(confirmDefaultBranch: Bool) async throws {
    let status = try await checkedStatus(confirmDefaultBranch: confirmDefaultBranch, verb: "push")
    guard let branch = status.head else { throw Self.refused("Not on a branch.") }
    let target = try await pushTarget(branch: branch)
    if !confirmDefaultBranch, await isDefault(target.branch) {
      throw WireError(code: .needsConfirmation, message: "This pushes to \(target.branch). Confirm to push.")
    }
    let upstream = target.setUpstream ? ["--set-upstream"] : []
    let refspec = "refs/heads/\(branch):refs/heads/\(target.branch)"
    do {
      _ = try await git.write(["push", "--porcelain"] + upstream + ["--", target.remote, refspec])
    } catch let GitCommand.Failure.failed(_, output) where output.contains("rejected]") {
      throw Self.refused("The remote rejected the push. It may have new commits: pull on the Mac first.")
    } catch {
      throw Self.describe(error, fallback: "git push failed. Check the Mac's network and credentials.")
    }
  }

  // MARK: - Checks

  /// The status, after refusing conflicts, an operation in progress, a detached HEAD, and the default branch
  /// without confirmation.
  private func checkedStatus(confirmDefaultBranch: Bool, verb: String) async throws -> GitStatusParser.Status {
    let status: GitStatusParser.Status
    do {
      status = try await reader.status()
    } catch {
      throw Self.describe(error, fallback: "git status failed in this worktree.")
    }
    if status.files.contains(where: { $0.status == .conflicted }) {
      throw Self.refused("This worktree has conflicts. Resolve them on the Mac first.")
    }
    if let operation = await reader.operationInProgress() {
      throw Self.refused("A \(operation) is in progress. Finish it on the Mac first.")
    }
    guard let branch = status.head else { throw Self.refused("Not on a branch (detached HEAD).") }
    if !confirmDefaultBranch, await isDefault(branch) {
      throw WireError(code: .needsConfirmation, message: "You are about to \(verb) \(branch). Confirm to go ahead.")
    }
    return status
  }

  func isDefault(_ branch: String) async -> Bool {
    if WorktreeReader.protectedBranches.contains(branch) {
      return true
    }
    return await reader.defaultBranchRef()?.name == branch
  }

  struct PushTarget: Equatable {
    var remote: String
    var branch: String
    var setUpstream: Bool
  }

  /// The configured upstream (`branch.<name>.remote` and `.merge`), else origin (or the only remote).
  func pushTarget(branch: String) async throws -> PushTarget {
    let remote = await config("branch.\(branch).remote")
    let merge = await config("branch.\(branch).merge")
    if let remote, remote != ".", let merge, merge.hasPrefix("refs/heads/") {
      return PushTarget(remote: remote, branch: String(merge.dropFirst("refs/heads/".count)), setUpstream: false)
    }
    let remotes = await (try? git.read(["remote"]))?.stdoutString.split(separator: "\n").map(String.init) ?? []
    guard let chosen = remotes.contains("origin") ? "origin" : (remotes.count == 1 ? remotes.first : nil) else {
      throw Self.refused("This repository has no remote to push to.")
    }
    return PushTarget(remote: chosen, branch: branch, setUpstream: true)
  }

  private func config(_ key: String) async -> String? {
    guard let result = try? await git.read(["config", "--get", key]) else { return nil }
    let value = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }

  @discardableResult
  private func run(_ arguments: [String], in command: GitCommand, failure: String) async throws -> CommandResult {
    do {
      return try await command.write(arguments)
    } catch {
      throw Self.describe(error, fallback: failure)
    }
  }

  /// git's own output stays on the host (it can name paths and remotes); the phone gets a sentence.
  static func describe(_ error: any Error, fallback: String) -> WireError {
    switch error {
    case let error as WireError: error
    case CommandRunnerError.timedOut: WireError(code: .adapterFailed, message: "git took too long and was stopped.")
    default: WireError(code: .adapterFailed, message: fallback)
    }
  }
}
