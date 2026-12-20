import Foundation
@testable import TamokProtocol
import Testing

/// Golden fixtures and safety validation tests for cross-host session handoff wire types.
@Suite(.timeLimit(.minutes(5)))
struct SessionHandoffFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let sampleExportRequest = HandoffExportRequest(
    sessionId: "zmx:supa-0001",
    worktreePath: nil,
    includeUncommitted: true,
    includeUntracked: true,
    note: "Finish the failing test on the Linux host."
  )

  static let sampleSummary = HandoffSummary(
    repoName: "tamok",
    remoteURL: "https://github.com/hardmax-as/tamok.git",
    sourceBranch: "feat/session-handoff",
    headCommit: "0123456789abcdef0123456789abcdef01234567",
    baseCommit: "fedcba9876543210fedcba9876543210fedcba98",
    unpushedCommitCount: 2,
    uncommittedFileCount: 1,
    untrackedFileCount: 1,
    bundleBytes: 17,
    patchBytes: 54,
    untrackedBytes: 15,
    exportedAt: sampleDate
  )

  static let sampleExportResponse = HandoffExportResponse(
    summary: sampleSummary,
    bundleRef: "refs/heads/feat/session-handoff",
    bundleData: Data("# v2 git bundle\n\n".utf8),
    uncommittedPatch: Data(
      "--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-old\n+new\n".utf8
    ),
    untrackedFiles: [
      HandoffUntrackedFile(
        relativePath: "notes/todo.txt",
        content: Data("verify on linux".utf8),
        isExecutable: false
      ),
    ],
    note: "Finish the failing test on the Linux host."
  )

  static let sampleImportRequest = HandoffImportRequest(
    targetRepoPath: "/home/dev/repos/tamok",
    branchName: "handoff/feat-session-handoff-20261127-160000",
    handoff: sampleExportResponse,
    writeHandoffNoteFile: false
  )

  static let sampleImportResponse = HandoffImportResponse(
    repoPath: "/home/dev/repos/tamok",
    worktreePath: "/home/dev/repos/tamok-worktrees/handoff-feat-session-handoff-20261127-160000",
    branch: "handoff/feat-session-handoff-20261127-160000",
    headCommit: "0123456789abcdef0123456789abcdef01234567",
    appliedCommitCount: 2,
    appliedPatch: true,
    appliedUntrackedCount: 1,
    handoffNotePath: nil,
    readyPromptNote: "Continued from cross-host session handoff.\nRepository: tamok",
    importedAt: sampleDate
  )

  @Test func goldenFixturesRoundTrip() throws {
    try assertGolden(Self.sampleExportRequest, file: "handoff-export-request.v1.json")
    try assertGolden(Self.sampleExportResponse, file: "handoff-export-response.v1.json")
    try assertGolden(Self.sampleImportRequest, file: "handoff-import-request.v1.json")
    try assertGolden(Self.sampleImportResponse, file: "handoff-import-response.v1.json")
  }

  @Test func validatesSafeRequestsAndRejectsUnsafeInputs() throws {
    try SessionHandoffSafety.validateExportRequest(Self.sampleExportRequest)
    try SessionHandoffSafety.validateExportPayload(Self.sampleExportResponse)
    try SessionHandoffSafety.validateImportRequest(Self.sampleImportRequest)

    #expect(throws: SessionHandoffValidationError.missingExportTarget) {
      try SessionHandoffSafety.validateExportRequest(HandoffExportRequest())
    }
    #expect(throws: SessionHandoffValidationError.invalidRepoPath) {
      try SessionHandoffSafety.validateExportRequest(HandoffExportRequest(worktreePath: "/repo/../etc"))
    }
    #expect(throws: SessionHandoffValidationError.unsupportedVersion(2)) {
      try SessionHandoffSafety.validateExportRequest(HandoffExportRequest(version: 2, sessionId: "s1"))
    }

    var badBranch = Self.sampleImportRequest
    badBranch.branchName = "main"
    #expect(throws: SessionHandoffValidationError.invalidBranchName) {
      try SessionHandoffSafety.validateImportRequest(badBranch)
    }

    var traversalUntracked = Self.sampleExportResponse
    traversalUntracked.untrackedFiles = [
      HandoffUntrackedFile(relativePath: "../escape.txt", content: Data("x".utf8)),
    ]
    #expect(throws: SessionHandoffValidationError.unsafePath("../escape.txt")) {
      try SessionHandoffSafety.validateExportPayload(traversalUntracked)
    }

    var gitDirUntracked = Self.sampleExportResponse
    gitDirUntracked.untrackedFiles = [
      HandoffUntrackedFile(relativePath: ".git/config", content: Data("x".utf8)),
    ]
    #expect(throws: SessionHandoffValidationError.unsafePath(".git/config")) {
      try SessionHandoffSafety.validateExportPayload(gitDirUntracked)
    }

    var binaryUntracked = Self.sampleExportResponse
    binaryUntracked.untrackedFiles = [
      HandoffUntrackedFile(relativePath: "bin.dat", content: Data([0x00, 0x01, 0x02])),
    ]
    #expect(throws: SessionHandoffValidationError.binaryContentNotSupported("bin.dat")) {
      try SessionHandoffSafety.validateExportPayload(binaryUntracked)
    }
  }

  @Test func validatesPatchSymlinkModesAndHeaderPaths() {
    let badPatches = [
      "diff --git a/link b/link\nnew file mode 120000\n--- /dev/null\n+++ b/link\n",
      "diff --git a/link b/link\nnew file mode 0120000\n--- /dev/null\n+++ b/link\n",
      "diff --git a/link b/link\nnew file mode 120777\n--- /dev/null\n+++ b/link\n",
      "diff --git a/link b/link\nnew file mode 0120777\n--- /dev/null\n+++ b/link\n",
      "diff --git a/link b/link\nold mode 100644\nnew mode 0120000\n",
      "diff --git a/link b/link\nold mode 100644\nnew mode 0120777\n",
      "diff --git a/link b/link\ndeleted file mode 0120000\n",
      "diff --git a/sub b/sub\nnew file mode 160000\n",
      "diff --git a/link b/link\nindex 1111111..2222222 120000\n--- a/link\n+++ b/link\n",
      "diff --git a/link b/link\nindex 1111111..2222222 0120777\n--- a/link\n+++ b/link\n",
      "--- a/../outside.txt\n+++ b/../outside.txt\n",
      "diff --git a/../outside.txt b/ok.txt\n",
      "diff --git a/ok.txt b/ok.txt\ncopy from ../outside.txt\ncopy to ok.txt\n",
      "diff --git a/ok.txt b/ok.txt\ncopy from ok.txt\ncopy to ../outside.txt\n",
      "diff --git \"a/\\056\\056/escape.txt\" \"b/ok.txt\"\n",
      "--- \"a/ok.txt\"\n+++ \"b/\\056\\056/escape.txt\"\n",
    ]
    for patch in badPatches {
      var candidate = Self.sampleExportResponse
      candidate.uncommittedPatch = Data(patch.utf8)
      #expect(throws: SessionHandoffValidationError.self) {
        try SessionHandoffSafety.validateExportPayload(candidate)
      }
    }
  }

  @Test func validatesPatchRegularHunksBinaryAndSizeCaps() throws {
    var validRegular = Self.sampleExportResponse
    validRegular.uncommittedPatch = Data(
      """
      diff --git a/README.md b/README.md
      index 1111111..2222222 100644
      --- a/README.md
      +++ b/README.md
      @@ -1,2 +1,2 @@
      --- separator line
      +kept line
       context

      """.utf8
    )
    try SessionHandoffSafety.validateExportPayload(validRegular)

    var binaryPatch = Self.sampleExportResponse
    binaryPatch.uncommittedPatch = Data("diff --git a/a.png b/a.png\nGIT binary patch\n".utf8)
    #expect(throws: SessionHandoffValidationError.binaryContentNotSupported("unified patch")) {
      try SessionHandoffSafety.validateExportPayload(binaryPatch)
    }

    #expect(throws: SessionHandoffValidationError.bundleTooLarge(actual: 17, limit: 10)) {
      try SessionHandoffSafety.validateExportPayload(Self.sampleExportResponse, maxBundleBytes: 10)
    }
    #expect(throws: SessionHandoffValidationError.patchTooLarge(actual: 54, limit: 10)) {
      try SessionHandoffSafety.validateExportPayload(Self.sampleExportResponse, maxPatchBytes: 10)
    }
  }

  @Test func validatesSummaryFieldsAndEmptyBundleRules() throws {
    var emptyWithCommits = Self.sampleExportResponse
    emptyWithCommits.bundleData = Data()
    emptyWithCommits.summary.unpushedCommitCount = 1
    #expect(throws: SessionHandoffValidationError.emptyBundle) {
      try SessionHandoffSafety.validateExportPayload(emptyWithCommits)
    }

    var emptyWithZeroCommits = Self.sampleExportResponse
    emptyWithZeroCommits.bundleData = Data()
    emptyWithZeroCommits.summary.bundleBytes = 0
    emptyWithZeroCommits.summary.unpushedCommitCount = 0
    try SessionHandoffSafety.validateExportPayload(emptyWithZeroCommits)

    var badRepo = Self.sampleExportResponse
    badRepo.summary.repoName = "tamok\ninjected"
    #expect(throws: SessionHandoffValidationError.invalidSummaryField("repoName")) {
      try SessionHandoffSafety.validateExportPayload(badRepo)
    }

    var badBranch = Self.sampleExportResponse
    badBranch.summary.sourceBranch = "feat/\u{1B}[31mred\u{1B}[0m"
    #expect(throws: SessionHandoffValidationError.invalidSummaryField("sourceBranch")) {
      try SessionHandoffSafety.validateExportPayload(badBranch)
    }

    var longBranch = Self.sampleExportResponse
    longBranch.summary.sourceBranch = String(repeating: "a", count: SessionHandoffLimits.maxBranchBytes + 1)
    #expect(throws: SessionHandoffValidationError.invalidSummaryField("sourceBranch")) {
      try SessionHandoffSafety.validateExportPayload(longBranch)
    }

    // Prompt note formatting sanitizes repoName and sourceBranch defensively even if called directly.
    var rawSummary = Self.sampleSummary
    rawSummary.repoName = "repo\u{1B}[31m\nline2"
    rawSummary.sourceBranch = "feat/\u{07}x\nline2"
    let prompt = SessionHandoffSafety.buildReadyPromptNote(
      summary: rawSummary,
      destinationBranch: "handoff/test-1",
      worktreePath: "/tmp/wt",
      note: nil
    )
    #expect(!prompt.contains("\u{1B}") && !prompt.contains("\u{07}"))
    #expect(prompt.contains("Repository: repoline2"))
  }

  @Test func branchNamingAndRemoteSanitization() {
    let branch = SessionHandoffSafety.worktreeBranchName(
      sourceBranch: "feat/Fix Login #42!",
      at: Self.sampleDate,
      suffix: "a1b2"
    )
    #expect(branch == "handoff/feat-fix-login-42-20261127-160000-a1b2")
    #expect(SessionHandoffSafety.isSafeHandoffBranch(branch))
    #expect(!SessionHandoffSafety.isSafeHandoffBranch("main"))
    #expect(!SessionHandoffSafety.isSafeHandoffBranch("master"))
    #expect(!SessionHandoffSafety.isSafeHandoffBranch("HEAD"))
    #expect(!SessionHandoffSafety.isSafeHandoffBranch("handoff/../main"))
    #expect(!SessionHandoffSafety.isSafeHandoffBranch("feat/not-handoff"))

    let stripped = SessionHandoffSafety.sanitizedRemoteURL("https://user:secret@github.com/hardmax-as/tamok.git")
    #expect(stripped == "https://github.com/hardmax-as/tamok.git")
    #expect(
      SessionHandoffSafety.normalizedRemoteKey("git@github.com:hardmax-as/tamok.git")
        == SessionHandoffSafety.normalizedRemoteKey("https://github.com/hardmax-as/tamok")
    )

    let note = SessionHandoffSafety.sanitizeNote("Check \u{1B}[31mred\u{1B}[0m\u{07} tests\nnow")
    #expect(note == "Check red tests\nnow")
  }

  private func assertGolden<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: golden) == value)
    #expect(encoded == golden, "Encoded frame differs from \(file); re-record only for a deliberate protocol change")
  }
}
