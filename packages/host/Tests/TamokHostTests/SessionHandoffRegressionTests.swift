#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Security and correctness regression tests for PR #395 peer review findings.
@Suite(.timeLimit(.minutes(5)))
struct SessionHandoffRegressionTests {
  @Test func rejectsOctalSymlinkCreationAndExistingSymlinkRetargetingPatches() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    let exporter = HandoffExporter(allowedRoots: { [pair.sourceRepo.path] }, now: { HandoffTestFixture.fixedDate })
    let baseExport = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path), deviceId: "dev-1"
    )
    let importer = HandoffImporter(
      allowedRepoRoots: { [pair.destinationRepo.path] }, now: { HandoffTestFixture.fixedDate }
    )
    let patches = [
      "diff --git a/pwn b/pwn\nnew file mode 0120000\n--- /dev/null\n+++ b/pwn\n@@ -0,0 +1 @@\n+/etc/passwd\n",
      "diff --git a/pwn b/pwn\nnew file mode 0120777\n--- /dev/null\n+++ b/pwn\n@@ -0,0 +1 @@\n+/etc/passwd\n",
      "diff --git a/link b/link\nindex 1111111..2222222 120000\n"
        + "--- a/link\n+++ b/link\n@@ -1 +1 @@\n-a\n+/etc/passwd\n",
    ]
    for patch in patches {
      var tampered = baseExport
      tampered.uncommittedPatch = Data(patch.utf8)
      await expectValidationFailure {
        _ = try await importer.importHandoff(
          HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, handoff: tampered), deviceId: "dev-1"
        )
      }
    }
  }

  @Test func largeHistoryRepoHandsOffZeroAndIncrementalUnpushedCommitsUnderCap() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }
    try await seedLargeOriginHistory(pair)

    let limits = HandoffExporter.Limits(maxBundleBytes: 2048, maxPatchBytes: 64 * 1024)
    let exporter = HandoffExporter(
      limits: limits, allowedRoots: { [pair.sourceRepo.path] }, now: { HandoffTestFixture.fixedDate }
    )
    let importer = HandoffImporter(
      limits: limits, allowedRepoRoots: { [pair.destinationRepo.path] }, now: { HandoffTestFixture.fixedDate }
    )

    try Data("initial readme\nuncommitted on large repo\n".utf8).write(to: pair.sourceRepo.appending(path: "README.md"))
    let zeroExport = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path), deviceId: "dev-1"
    )
    #expect(zeroExport.summary.unpushedCommitCount == 0 && zeroExport.bundleData.isEmpty)
    let zeroImported = try await importer.importHandoff(
      HandoffImportRequest(
        targetRepoPath: pair.destinationRepo.path, branchName: "handoff/zero-unpushed", handoff: zeroExport
      ),
      deviceId: "dev-1"
    )
    #expect(zeroImported.appliedPatch)
    #expect(
      try String(
        contentsOf: URL(fileURLWithPath: zeroImported.worktreePath).appending(path: "README.md"),
        encoding: .utf8
      ) == "initial readme\nuncommitted on large repo\n"
    )

    try await HandoffTestFixture.runGit(["switch", "-q", "-c", "feat/small-tip"], in: pair.sourceRepo)
    try await HandoffTestFixture.commitFile("tip.txt", content: "tiny\n", message: "tiny tip", in: pair.sourceRepo)
    let incExport = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path), deviceId: "dev-1"
    )
    #expect(
      incExport.summary.unpushedCommitCount == 1 && !incExport.bundleData.isEmpty && incExport.bundleData.count <= 2048
    )
    let incImported = try await importer.importHandoff(
      HandoffImportRequest(
        targetRepoPath: pair.destinationRepo.path, branchName: "handoff/inc-tip", handoff: incExport
      ),
      deviceId: "dev-1"
    )
    #expect(
      try String(contentsOf: URL(fileURLWithPath: incImported.worktreePath).appending(path: "tip.txt"), encoding: .utf8)
        == "tiny\n"
    )
  }

  @Test func auditLogUsesActualPayloadBytesAndRejectsControlCharsInSummary() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    try await HandoffTestFixture.runGit(["switch", "-q", "-c", "feat/audit-bytes"], in: pair.sourceRepo)
    try await HandoffTestFixture.commitFile("delta.txt", content: "payload\n", message: "delta", in: pair.sourceRepo)
    let exporter = HandoffExporter(allowedRoots: { [pair.sourceRepo.path] }, now: { HandoffTestFixture.fixedDate })
    var exported = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path), deviceId: "dev-1"
    )
    exported.summary.bundleBytes = 0
    exported.summary.patchBytes = 0
    exported.summary.untrackedBytes = 0
    let expectedBytes = exported.bundleData.count + exported.uncommittedPatch.count
    #expect(expectedBytes > 0)

    let audit = AuditLog(directory: pair.root.appending(path: "audit"))
    let importer = HandoffImporter(
      allowedRepoRoots: { [pair.destinationRepo.path] }, audit: audit, now: { HandoffTestFixture.fixedDate }
    )
    _ = try await importer.importHandoff(
      HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, handoff: exported), deviceId: "dev-1"
    )
    let entries = await audit.entries()
    #expect(entries.count == 2 && entries[0].byteCount == expectedBytes && entries[1].byteCount == expectedBytes)

    var poisoned = exported
    poisoned.summary.sourceBranch = "feat/ok\ninjected"
    await expectValidationFailure {
      _ = try await importer.importHandoff(
        HandoffImportRequest(targetRepoPath: pair.destinationRepo.path, handoff: poisoned), deviceId: "dev-1"
      )
    }
    #expect(await audit.entries().count == 2)
  }

  @Test func writesHandoffNoteOnceAndSupportsNilNote() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    let exporter = HandoffExporter(allowedRoots: { [pair.sourceRepo.path] }, now: { HandoffTestFixture.fixedDate })
    let importer = HandoffImporter(
      allowedRepoRoots: { [pair.destinationRepo.path] }, now: { HandoffTestFixture.fixedDate }
    )
    let withNote = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path, note: "UNIQUE-HANDOFF-NOTE-123"), deviceId: "dev-1"
    )
    let importedWithNote = try await importer.importHandoff(
      HandoffImportRequest(
        targetRepoPath: pair.destinationRepo.path, branchName: "handoff/with-note",
        handoff: withNote, writeHandoffNoteFile: true
      ),
      deviceId: "dev-1"
    )
    let notePath = try #require(importedWithNote.handoffNotePath)
    let noteText = try String(contentsOfFile: notePath, encoding: .utf8)
    #expect(noteText.components(separatedBy: "UNIQUE-HANDOFF-NOTE-123").count == 2)

    let withoutNote = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path, note: nil), deviceId: "dev-1"
    )
    let importedWithoutNote = try await importer.importHandoff(
      HandoffImportRequest(
        targetRepoPath: pair.destinationRepo.path, branchName: "handoff/without-note",
        handoff: withoutNote, writeHandoffNoteFile: true
      ),
      deviceId: "dev-1"
    )
    #expect(importedWithoutNote.handoffNotePath != nil)
  }

  @Test func preservesExistingHandoffFileWithoutRollingBackImport() async throws {
    let pair = try await HandoffTestFixture.makeRepoPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }

    try await HandoffTestFixture.commitFile(
      "HANDOFF.md", content: "existing repo guide\n", message: "add HANDOFF.md", in: pair.sourceRepo
    )
    let exporter = HandoffExporter(allowedRoots: { [pair.sourceRepo.path] }, now: { HandoffTestFixture.fixedDate })
    let importer = HandoffImporter(
      allowedRepoRoots: { [pair.destinationRepo.path] }, now: { HandoffTestFixture.fixedDate }
    )
    let exported = try await exporter.export(
      HandoffExportRequest(worktreePath: pair.sourceRepo.path, note: "Do not overwrite"), deviceId: "dev-1"
    )
    let imported = try await importer.importHandoff(
      HandoffImportRequest(
        targetRepoPath: pair.destinationRepo.path, branchName: "handoff/preserve-existing",
        handoff: exported, writeHandoffNoteFile: true
      ),
      deviceId: "dev-1"
    )
    #expect(imported.handoffNotePath == nil)
    let preserved = try String(
      contentsOf: URL(fileURLWithPath: imported.worktreePath).appending(path: "HANDOFF.md"),
      encoding: .utf8
    )
    #expect(preserved == "existing repo guide\n")
  }

  @Test func nonBlockingUntrackedReadRefusesFifoImmediately() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let fifoPath = dir.appending(path: "untracked.fifo").path
    #expect(mkfifo(fifoPath, 0o600) == 0)

    // Simulates a TOCTOU swap where a FIFO replaces an untracked file after `git ls-files`.
    // Without O_NONBLOCK this call would block indefinitely waiting for a FIFO writer.
    do {
      _ = try HandoffGit.readSafeUntrackedFile(relativePath: "untracked.fifo", in: dir.path, maxBytes: 4096)
      Issue.record("Expected FIFO untracked file to be refused immediately")
    } catch let error as SessionHandoffError {
      #expect(error.auditCode == WireErrorCode.refused.rawValue)
    }
  }

  private func seedLargeOriginHistory(_ pair: HandoffTestFixture.RepoPair) async throws {
    let historyBytes: [UInt8] = (0 ..< 4096).map { idx in
      let mixed = (idx * 37 + idx / 11) & 0x3F
      return UInt8(mixed + 0x20)
    }
    let historyText = String(bytes: Data(historyBytes), encoding: .utf8) ?? ""
    try await HandoffTestFixture.commitFile("history.txt", content: historyText, message: "large", in: pair.sourceRepo)
    try await HandoffTestFixture.runGit(["push", "-q", "origin", "main"], in: pair.sourceRepo)
    try await HandoffTestFixture.runGit(["pull", "-q", "--ff-only", "origin", "main"], in: pair.destinationRepo)
  }

  private func expectValidationFailure(_ operation: () async throws -> Void) async {
    do {
      try await operation()
      Issue.record("Expected validation_failed error")
    } catch let error as SessionHandoffError {
      #expect(error.auditCode == "validation_failed", "Unexpected error: \(error)")
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }
}
