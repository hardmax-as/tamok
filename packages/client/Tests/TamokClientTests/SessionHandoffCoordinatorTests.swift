import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Unit tests for `SessionHandoffCoordinator` and `InMemorySessionHandoffClient`.
@Suite(.timeLimit(.minutes(5)))
struct SessionHandoffCoordinatorTests {
  private static let sampleDate = Date(timeIntervalSince1970: 1_800_000_000)

  private static func sampleExport() -> HandoffExportResponse {
    HandoffExportResponse(
      summary: HandoffSummary(
        repoName: "tamok",
        remoteURL: "https://github.com/hardmax-as/tamok.git",
        sourceBranch: "feat/handoff",
        headCommit: "0123456789abcdef0123456789abcdef01234567",
        baseCommit: "fedcba9876543210fedcba9876543210fedcba98",
        unpushedCommitCount: 3,
        uncommittedFileCount: 2,
        untrackedFileCount: 1,
        bundleBytes: 2048,
        patchBytes: 512,
        untrackedBytes: 128,
        exportedAt: sampleDate
      ),
      bundleRef: "refs/heads/feat/handoff",
      bundleData: Data("# v2 git bundle\n".utf8),
      uncommittedPatch: Data("--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-a\n+b\n".utf8),
      untrackedFiles: [HandoffUntrackedFile(relativePath: "notes.txt", content: Data("hello".utf8))],
      note: nil
    )
  }

  @Test func happyPathPreparesPreviewAutoMatchesRepoAndCompletesOnConfirm() async {
    let sourceClient = InMemorySessionHandoffClient(exportResponse: Self.sampleExport())
    let destClient = InMemorySessionHandoffClient()

    let source = HandoffSourceContext(
      sourceHostId: "host-mac",
      sourceHostName: "Mac Studio",
      sessionId: "zmx:s1",
      repoName: "tamok",
      branch: "feat/handoff",
      title: "Implement handoff"
    )
    let destinations = [
      HandoffHostTarget(id: "host-mac", name: "Mac Studio", repos: []),
      HandoffHostTarget(
        id: "host-linux",
        name: "Linux Box",
        repos: [
          RepoEntry(id: "/home/dev/other", name: "other", kind: .git),
          RepoEntry(id: "/home/dev/tamok", name: "tamok", kind: .git),
        ]
      ),
    ]

    let coordinator = SessionHandoffCoordinator(source: source, destinations: destinations) { hostId in
      hostId == "host-mac" ? sourceClient : (hostId == "host-linux" ? destClient : nil)
    }

    // Source host is excluded from destinations; matching repo is auto-selected.
    #expect(coordinator.destinations.count == 1)
    #expect(coordinator.selectedDestinationId == "host-linux")
    #expect(coordinator.targetRepoPath == "/home/dev/tamok")
    #expect(!coordinator.canConfirmHandOff)

    await coordinator.preparePreview()
    #expect(coordinator.phase.preview?.summary.unpushedCommitCount == 3)
    #expect(coordinator.canConfirmHandOff)
    #expect(destClient.importedRequests.isEmpty)

    coordinator.note = "Continue running swift test on Linux."
    coordinator.writeHandoffNoteFile = true
    await coordinator.confirmHandOff()

    #expect(coordinator.phase.result?.repoPath == "/home/dev/tamok")
    #expect(coordinator.phase.result?.branch.hasPrefix("handoff/feat-handoff-") == true)
    #expect(coordinator.phase.result?.appliedPatch == true)
    #expect(coordinator.phase.result?.appliedUntrackedCount == 1)
    #expect(coordinator.phase.result?.readyPromptNote.contains("Continue running swift test on Linux.") == true)
    #expect(destClient.importedRequests.count == 1)
    #expect(destClient.importedRequests.first?.writeHandoffNoteFile == true)
  }

  @Test func refusesInvalidBranchAndSurfacesHostErrors() async {
    let sourceClient = InMemorySessionHandoffClient(exportResponse: Self.sampleExport())
    let destClient = InMemorySessionHandoffClient(importError: .conflict("Patch conflict; rolled back."))

    let source = HandoffSourceContext(
      sourceHostId: "host-a",
      sourceHostName: "Host A",
      sessionId: "zmx:s1",
      repoName: "tamok",
      title: "Work"
    )
    let dest = HandoffHostTarget(
      id: "host-b",
      name: "Host B",
      repos: [RepoEntry(id: "/srv/tamok", name: "tamok", kind: .git)]
    )

    let coordinator = SessionHandoffCoordinator(source: source, destinations: [dest]) { hostId in
      hostId == "host-a" ? sourceClient : destClient
    }

    await coordinator.preparePreview()
    coordinator.customBranchName = "main"
    #expect(!coordinator.canConfirmHandOff)
    #expect(coordinator.inputValidationError != nil)

    coordinator.customBranchName = "handoff/custom-check"
    #expect(coordinator.canConfirmHandOff)

    await coordinator.confirmHandOff()
    #expect(coordinator.phase == .failed("Patch conflict; rolled back."))
  }

  @Test func failsGracefullyWhenNoOtherHostIsPaired() async {
    let source = HandoffSourceContext(
      sourceHostId: "host-only",
      sourceHostName: "Only Mac",
      sessionId: "zmx:s1",
      repoName: "tamok",
      title: "Solo"
    )
    let coordinator = SessionHandoffCoordinator(
      source: source,
      destinations: [HandoffHostTarget(id: "host-only", name: "Only Mac")]
    ) { _ in nil }

    #expect(coordinator.destinations.isEmpty)
    #expect(!coordinator.canConfirmHandOff)
    await coordinator.preparePreview()
    #expect(coordinator.phase.errorMessage?.contains("at least two hosts") == true)
  }
}
