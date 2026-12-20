import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Shared temporary Git repository fixture helpers for session handoff tests.
enum HandoffTestFixture {
  static let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

  struct RepoPair {
    let root: URL
    let bareOrigin: URL
    let sourceRepo: URL
    let destinationRepo: URL
  }

  static func makeRepoPair() async throws -> RepoPair {
    let root = try makeTempDirectory()
    let bare = root.appending(path: "origin.git")
    let source = root.appending(path: "source/app")
    let destination = root.appending(path: "dest/app")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    try await runGit(["init", "-q", "-b", "main"], in: source)
    try await configureIdentity(in: source)
    try Data("initial readme\n".utf8).write(to: source.appending(path: "README.md"))
    try await runGit(["add", "README.md"], in: source)
    try await runGit(["commit", "-qm", "initial commit"], in: source)

    try await runGit(["init", "-q", "--bare", "-b", "main", bare.path], in: root)
    try await runGit(["remote", "add", "origin", bare.path], in: source)
    try await runGit(["push", "-q", "-u", "origin", "main"], in: source)
    try await runGit(["clone", "-q", bare.path, destination.path], in: root)
    try await configureIdentity(in: destination)
    return RepoPair(root: root, bareOrigin: bare, sourceRepo: source, destinationRepo: destination)
  }

  static func configureIdentity(in repo: URL) async throws {
    try await runGit(["config", "user.name", "Handoff Test"], in: repo)
    try await runGit(["config", "user.email", "handoff@example.invalid"], in: repo)
    try await runGit(["config", "commit.gpgsign", "false"], in: repo)
  }

  @discardableResult
  static func runGit(_ args: [String], in directory: URL) async throws -> String {
    let result = try await ProcessCommandRunner().run(CommandRequest(
      HandoffGit.defaultGitExecutable(),
      ["-C", directory.path, "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false"] + args,
      timeout: .seconds(20),
      maxOutputBytes: 256 * 1024,
      environment: HandoffGit.sanitizedEnvironment(),
      inheritsEnvironment: false
    ))
    guard result.status == 0 else {
      let stderr = String(bytes: result.stderr, encoding: .utf8) ?? ""
      throw SessionHandoffError.gitFailed("git \(args.joined(separator: " ")) failed: \(stderr)")
    }
    return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func commitFile(_ name: String, content: String, message: String, in repo: URL) async throws {
    try Data(content.utf8).write(to: repo.appending(path: name))
    try await runGit(["add", name], in: repo)
    try await runGit(["commit", "-qm", message], in: repo)
  }
}

/// Unit and integration tests for `HandoffExporter` and `HandoffImporter` using real temporary Git repos.
@Suite(.timeLimit(.minutes(5)))
struct SessionHandoffTests {
  @Test func cleanBranchHandoffCreatesIsolatedWorktreeAndAuditsBothHosts() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    try await HandoffTestFixture.runGit(["switch", "-q", "-c", "feat/login-fix"], in: pair.sourceRepo)
    try await HandoffTestFixture.commitFile(
      "login.txt",
      content: "login fix\n",
      message: "feat: login",
      in: pair.sourceRepo
    )
    let sourceHead = try await HandoffTestFixture.runGit(["rev-parse", "HEAD"], in: pair.sourceRepo)

    let sourceAudit = AuditLog(directory: pair.root.appending(path: "source-audit"))
    let destAudit = AuditLog(directory: pair.root.appending(path: "dest-audit"))
    let exporter = HandoffExporter(
      resolveSessionWorktree: { $0 == "zmx:s1" ? pair.sourceRepo.path : nil },
      audit: sourceAudit,
      now: { HandoffTestFixture.fixedDate }
    )
    let exported = try await exporter.export(
      HandoffExportRequest(sessionId: "zmx:s1", note: "Run full test suite on Linux."),
      deviceId: "dev-mac"
    )
    #expect(exported.summary.sourceBranch == "feat/login-fix")
    #expect(exported.summary.headCommit == sourceHead && exported.summary.unpushedCommitCount == 1)

    let importer = HandoffImporter(
      allowedRepoRoots: { [pair.destinationRepo.path] },
      audit: destAudit,
      now: { HandoffTestFixture.fixedDate }
    )
    let imported = try await importer.importHandoff(
      HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, handoff: exported),
      deviceId: "dev-mac"
    )
    #expect(imported.branch.hasPrefix("handoff/feat-login-fix-"))
    #expect(imported.headCommit == sourceHead && !imported.appliedPatch)
    #expect(imported.readyPromptNote.contains("Run full test suite on Linux."))

    let destMain = try await HandoffTestFixture.runGit(["symbolic-ref", "--short", "HEAD"], in: pair.destinationRepo)
    #expect(destMain == "main")
    let worktreeURL = URL(fileURLWithPath: imported.worktreePath)
    #expect(try await HandoffTestFixture.runGit(["rev-parse", "HEAD"], in: worktreeURL) == sourceHead)
    #expect(try String(contentsOf: worktreeURL.appending(path: "login.txt"), encoding: .utf8) == "login fix\n")

    try await assertCleanAuditPair(sourceAudit: sourceAudit, destAudit: destAudit, forbiddenSecret: "login fix")
  }

  @Test func unpushedCommitsWithUncommittedEditsUntrackedAndHandoffNote() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    try await HandoffTestFixture.runGit(["switch", "-q", "-c", "feat/wip-transfer"], in: pair.sourceRepo)
    try await HandoffTestFixture.commitFile("a.txt", content: "commit 1\n", message: "commit 1", in: pair.sourceRepo)
    try await HandoffTestFixture.commitFile("b.txt", content: "commit 2\n", message: "commit 2", in: pair.sourceRepo)
    try Data("initial readme\nmodified line\n".utf8).write(to: pair.sourceRepo.appending(path: "README.md"))

    let scriptURL = pair.sourceRepo.appending(path: "scripts/check.sh")
    try FileManager.default.createDirectory(
      at: scriptURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data("#!/bin/sh\necho ok\n".utf8).write(to: scriptURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

    let exporter = HandoffExporter(allowedRoots: { [pair.sourceRepo.path] }, now: { HandoffTestFixture.fixedDate })
    let exported = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path, note: "Check check.sh output."),
      deviceId: "dev-1"
    )
    #expect(exported.summary.unpushedCommitCount == 2 && exported.summary.uncommittedFileCount == 1)
    #expect(exported.untrackedFiles.first?.isExecutable == true)

    let importer = HandoffImporter(
      allowedRepoRoots: { [pair.destinationRepo.path] },
      now: { HandoffTestFixture.fixedDate }
    )
    let imported = try await importer.importHandoff(
      HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, handoff: exported, writeHandoffNoteFile: true),
      deviceId: "dev-1"
    )
    #expect(imported.appliedPatch && imported.appliedUntrackedCount == 1 && imported.handoffNotePath != nil)

    let worktreeURL = URL(fileURLWithPath: imported.worktreePath)
    #expect(try String(contentsOf: worktreeURL.appending(path: "README.md"), encoding: .utf8) ==
      "initial readme\nmodified line\n")
    let copiedScript = worktreeURL.appending(path: "scripts/check.sh")
    let perms = try (FileManager.default.attributesOfItem(atPath: copiedScript.path)[.posixPermissions] as? NSNumber)?
      .intValue ?? 0
    #expect((perms & 0o100) != 0)
    #expect(try await HandoffTestFixture.runGit(["diff", "--cached", "--name-only"], in: worktreeURL).isEmpty)
    #expect(try String(contentsOf: worktreeURL.appending(path: "HANDOFF.md"), encoding: .utf8)
      .contains("Check check.sh output."))
  }

  @Test func enforcesBundleAndPatchSizeCaps() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    try await HandoffTestFixture.runGit(["switch", "-q", "-c", "feat/large"], in: pair.sourceRepo)
    let bigText = String(repeating: "abcdef0123456789\n", count: 400)
    try Data(bigText.utf8).write(to: pair.sourceRepo.appending(path: "README.md"))

    let tinyPatch = HandoffExporter(
      limits: .init(maxBundleBytes: 1024 * 1024, maxPatchBytes: 256),
      allowedRoots: { [pair.sourceRepo.path] }
    )
    await expectPayloadTooLarge {
      _ = try await tinyPatch.export(HandoffExportRequest(worktreePath: pair.sourceRepo.path), deviceId: "dev-1")
    }

    // Commit the large file so unpushedCount == 1 and an incremental bundle is generated and exceeds 64 bytes.
    try await HandoffTestFixture.runGit(["add", "README.md"], in: pair.sourceRepo)
    try await HandoffTestFixture.runGit(["commit", "-qm", "feat: large commit"], in: pair.sourceRepo)

    let tinyBundle = HandoffExporter(
      limits: .init(maxBundleBytes: 64, maxPatchBytes: 1024 * 1024),
      allowedRoots: { [pair.sourceRepo.path] }
    )
    await expectPayloadTooLarge {
      _ = try await tinyBundle.export(
        HandoffExportRequest(worktreePath: pair.sourceRepo.path, includeUncommitted: false),
        deviceId: "dev-1"
      )
    }
  }

  @Test func refusesSymlinksAndBinaryFilesOnExport() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    let exporter = HandoffExporter(allowedRoots: { [pair.sourceRepo.path] })
    let outsideFile = pair.root.appending(path: "secret.txt")
    try Data("secret".utf8).write(to: outsideFile)
    let symlinkURL = pair.sourceRepo.appending(path: "escape-link.txt")
    try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideFile)
    await expectHandoffError(code: WireErrorCode.refused.rawValue) {
      _ = try await exporter.export(HandoffExportRequest(worktreePath: pair.sourceRepo.path), deviceId: "dev-1")
    }
    try FileManager.default.removeItem(at: symlinkURL)

    let binaryURL = pair.sourceRepo.appending(path: "blob.bin")
    try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: binaryURL)
    await expectHandoffError(code: "validation_failed") {
      _ = try await exporter.export(HandoffExportRequest(worktreePath: pair.sourceRepo.path), deviceId: "dev-1")
    }
  }

  @Test func refusesPathTraversalAndUncatalogedDestinationOnImport() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    let exporter = HandoffExporter(allowedRoots: { [pair.sourceRepo.path] })
    let clean = try await exporter.export(HandoffExportRequest(worktreePath: pair.sourceRepo.path), deviceId: "dev-1")

    let emptyImporter = HandoffImporter(allowedRepoRoots: { [] })
    await expectHandoffError(code: WireErrorCode.refused.rawValue) {
      _ = try await emptyImporter.importHandoff(
        HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, handoff: clean), deviceId: "dev-1"
      )
    }

    var traversal = clean
    traversal.untrackedFiles = [HandoffUntrackedFile(relativePath: "../escape.txt", content: Data("x".utf8))]
    let importer = HandoffImporter(allowedRepoRoots: { [pair.destinationRepo.path] })
    await expectHandoffError(code: "validation_failed") {
      _ = try await importer.importHandoff(
        HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, handoff: traversal), deviceId: "dev-1"
      )
    }
  }

  @Test func conflictDuringPatchApplyRollsBackWorktreeAndBranchCleanly() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    let exporter = HandoffExporter(allowedRoots: { [pair.sourceRepo.path] }, now: { HandoffTestFixture.fixedDate })
    var exported = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path),
      deviceId: "dev-1"
    )
    exported.uncommittedPatch = Data(
      "diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-missing\n+new\n".utf8
    )

    let audit = AuditLog(directory: pair.root.appending(path: "audit"))
    let branchName = "handoff/conflict-rollback-test"
    let importer = HandoffImporter(
      allowedRepoRoots: { [pair.destinationRepo.path] }, audit: audit, now: { HandoffTestFixture.fixedDate }
    )
    await expectHandoffError(code: "conflict") {
      _ = try await importer.importHandoff(
        HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, branchName: branchName, handoff: exported),
        deviceId: "dev-1"
      )
    }

    #expect(try await HandoffTestFixture.runGit(["branch", "--list", branchName], in: pair.destinationRepo).isEmpty)
    #expect(!FileManager.default
      .fileExists(atPath: pair.destinationRepo.path + "-worktrees/handoff-conflict-rollback-test"))
    #expect(try await !(HandoffTestFixture.runGit(["worktree", "list", "--porcelain"], in: pair.destinationRepo))
      .contains(branchName))
    let entries = await audit.entries()
    #expect(entries.count == 2 && entries[1].result == "conflict")
  }

  @Test func stripsGitEnvironmentVariablesWhenRunningGit() {
    let poisoned: [String: String] = [
      "PATH": "/usr/bin:/bin",
      "HOME": "/Users/example",
      "GIT_DIR": "/tmp/evil/.git",
      "GIT_WORK_TREE": "/tmp/evil",
      "GIT_INDEX_FILE": "/tmp/evil/index",
      "GIT_CONFIG_GLOBAL": "/tmp/evil/config",
      "GIT_CONFIG_PARAMETERS": "'core.sshCommand=evil'",
    ]
    let sanitized = HandoffGit.sanitizedEnvironment(from: poisoned)
    for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_PARAMETERS"] {
      #expect(sanitized[key] == nil, "Expected \(key) to be stripped")
    }
    #expect(sanitized["GIT_TERMINAL_PROMPT"] == "0")
    #expect(sanitized["GIT_OPTIONAL_LOCKS"] == "0")
    #expect(sanitized["GIT_LITERAL_PATHSPECS"] == "1")
  }

  private func assertCleanAuditPair(sourceAudit: AuditLog, destAudit: AuditLog, forbiddenSecret: String) async throws {
    let sourceEntries = await sourceAudit.entries()
    #expect(sourceEntries.count == 2 && sourceEntries[0].kind == .handoffExport && sourceEntries[1].result == "ok")
    let destEntries = await destAudit.entries()
    #expect(destEntries.count == 2 && destEntries[0].kind == .handoffImport && destEntries[1].result == "ok")
    let rawAudit = try String(contentsOf: destAudit.url, encoding: .utf8)
    #expect(!rawAudit.contains(forbiddenSecret))
  }

  private func expectPayloadTooLarge(_ operation: () async throws -> Void) async {
    await expectHandoffError(code: WireErrorCode.tooLarge.rawValue, operation)
  }

  private func expectHandoffError(
    code expectedCode: String,
    _ operation: () async throws -> Void
  ) async {
    do {
      try await operation()
      Issue.record("Expected SessionHandoffError(\(expectedCode)) to be thrown")
    } catch let error as SessionHandoffError {
      #expect(error.auditCode == expectedCode, "Unexpected error: \(error)")
    } catch {
      Issue.record("Unexpected non-handoff error: \(error)")
    }
  }
}
