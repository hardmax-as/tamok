import Foundation
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(2)))
struct WorktreeGitActionsTests {
  @Test func parsesPorcelainV2StatusAheadBehindAndCounts() {
    let output = """
    # branch.oid 1234567890abcdef
    # branch.head feat/git-actions
    # branch.upstream origin/feat/git-actions
    # branch.ab +2 -1
    1 M. N... 100644 100644 100644 a b Sources/A.swift
    1 .M N... 100644 100644 100644 a b Sources/B.swift
    1 MM N... 100644 100644 100644 a b Sources/C.swift
    ? Sources/NewFile.swift
    """
    let status = WorktreeGitActions.parsePorcelainV2(
      output, hasRemote: true, latestCommitSubject: "feat: add actions"
    )
    #expect(status.branch == "feat/git-actions")
    #expect(!status.isDetachedHead)
    #expect(!status.isDefaultBranch)
    #expect(status.upstream == "origin/feat/git-actions")
    #expect(status.aheadCount == 2)
    #expect(status.behindCount == 1)
    #expect(status.stagedCount == 2)
    #expect(status.unstagedCount == 2)
    #expect(status.untrackedCount == 1)
    #expect(status.canCommitStageAll)
    #expect(status.canCommitStagedOnly)
    #expect(status.canPush)
    #expect(status.canOpenPullRequest)
  }

  @Test func validatesBranchNamesAndRejectsFlags() {
    #expect(WorktreeGitActions.isValidBranchName("feat/git-actions"))
    #expect(WorktreeGitActions.isValidBranchName("main"))
    #expect(!WorktreeGitActions.isValidBranchName(""))
    #expect(!WorktreeGitActions.isValidBranchName("--force"))
    #expect(!WorktreeGitActions.isValidBranchName("bad branch"))
  }

  @Test func commitsAndPushesExplicitlyToBareRemote() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "git-actions-test-" + UUID().uuidString, isDirectory: true
    )
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    let bare = temp.appendingPathComponent("remote.git", isDirectory: true)
    let repo = temp.appendingPathComponent("repo", isDirectory: true)
    try runGit(["init", "--bare", bare.path])
    try runGit(["init", "-b", "main", repo.path])
    try runGit(["-C", repo.path, "config", "user.name", "Tamok Test"])
    try runGit(["-C", repo.path, "config", "user.email", "test@example.com"])
    try runGit(["-C", repo.path, "config", "commit.gpgsign", "false"])
    try runGit(["-C", repo.path, "remote", "add", "origin", bare.path])

    let readme = repo.appendingPathComponent("README.md")
    try Data("hello\n".utf8).write(to: readme)
    try runGit(["-C", repo.path, "add", "README.md"])
    try runGit(["-C", repo.path, "commit", "-m", "initial"])
    try runGit(["-C", repo.path, "push", "-u", "origin", "main"])

    try runGit(["-C", repo.path, "checkout", "-b", "feat/demo"])
    let file = repo.appendingPathComponent("note.txt")
    try Data("first line\n".utf8).write(to: file)

    let before = try #require(WorktreeGitActions.readStatus(root: repo.path))
    #expect(before.branch == "feat/demo")
    #expect(before.untrackedCount == 1)
    #expect(before.canCommitStageAll)
    #expect(!before.canCommitStagedOnly)

    #expect(throws: WorktreeGitActions.ActionError.invalidMessage) {
      _ = try WorktreeGitActions.commit(root: repo.path, message: "   ", stageAll: true)
    }
    #expect(throws: WorktreeGitActions.ActionError.nothingToCommit) {
      _ = try WorktreeGitActions.commit(root: repo.path, message: "feat: staged only", stageAll: false)
    }

    let commitOutcome = try WorktreeGitActions.commit(
      root: repo.path, message: "feat: add note file", stageAll: true
    )
    #expect(commitOutcome.summary.hasPrefix("Committed "))
    #expect(commitOutcome.detail == "feat: add note file")

    let afterCommit = try #require(WorktreeGitActions.readStatus(root: repo.path))
    #expect(!afterCommit.hasWorkingChanges)
    #expect(afterCommit.canPush)

    let pushOutcome = try WorktreeGitActions.push(
      root: repo.path, branch: "feat/demo", hasUpstream: afterCommit.upstream != nil
    )
    #expect(pushOutcome.summary == "Pushed feat/demo")

    let afterPush = try #require(WorktreeGitActions.readStatus(root: repo.path))
    #expect(afterPush.upstream == "origin/feat/demo")
    #expect(afterPush.aheadCount == 0)
    #expect(!afterPush.canPush)
  }

  @Test func pushRefusesProtectedBranchAndMismatchedUpstreamMergeRef() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "tamok-push-guard-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let origin = root.appending(path: "origin.git")
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    try runGit(["init", "--bare", "-b", "main", origin.path])
    try runGit(["init", "-b", "main", repo.path])
    try runGit(["-C", repo.path, "config", "user.email", "test@example.com"])
    try runGit(["-C", repo.path, "config", "user.name", "Test User"])
    try runGit(["-C", repo.path, "remote", "add", "origin", origin.path])
    try Data("v1\n".utf8).write(to: repo.appending(path: "f.txt"))
    try runGit(["-C", repo.path, "add", "f.txt"])
    try runGit(["-C", repo.path, "commit", "-m", "initial"])
    try runGit(["-C", repo.path, "push", "-u", "origin", "main"])

    // Protected default branch requires explicit allowProtectedBranch: true.
    #expect(throws: WorktreeGitActions.ActionError.protectedBranch("main")) {
      _ = try WorktreeGitActions.push(root: repo.path, branch: "main", hasUpstream: true)
    }

    // Feature branch tracking origin/main (common after `git checkout -b feat origin/main`) must be refused.
    try runGit(["-C", repo.path, "checkout", "-b", "feat/miswired", "--track", "origin/main"])
    try Data("v2\n".utf8).write(to: repo.appending(path: "f.txt"))
    try runGit(["-C", repo.path, "add", "f.txt"])
    try runGit(["-C", repo.path, "commit", "-m", "feat commit"])
    #expect(throws: WorktreeGitActions.ActionError.mismatchedUpstream(
      branch: "feat/miswired",
      mergeRef: "refs/heads/main"
    )) {
      _ = try WorktreeGitActions.push(root: repo.path, branch: "feat/miswired", hasUpstream: true)
    }
  }

  private func runGit(_ args: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = args
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
  }
}
