import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// View-model and eligibility tests for cross-host session handoff in Tamok Workspace.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SessionHandoffWorkspaceTests {
  private final class MemoryRecords: WorkspaceRecordStoring {
    var items: [SavedWorkspaceHost] = []
    func load() throws -> [SavedWorkspaceHost] {
      items
    }

    func save(_ record: HostRecord) throws {
      items.removeAll { $0.id == record.id }
      items.append(SavedWorkspaceHost(id: record.id, endpoint: record.endpoint, record: record))
    }

    func delete(id: String) throws {
      items.removeAll { $0.id == id }
    }
  }

  private func makeRecord(id: String, host: String, name: String) throws -> SavedWorkspaceHost {
    let endpoint = try HostEndpoint(userInput: host)
    let record = HostRecord(
      id: id,
      endpoint: endpoint,
      deviceId: "dev-\(id)",
      token: "tok-\(id)",
      hostName: name,
      pairedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    return SavedWorkspaceHost(id: id, endpoint: endpoint, record: record)
  }

  private func sampleSession(id: String, repoRoot: String, branch: String) -> SessionSummary {
    SessionSummary(
      id: id,
      title: "Fix build script",
      agent: "claude",
      source: "zmx",
      cwd: repoRoot,
      state: .idle,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
      repoRoot: repoRoot,
      branch: branch
    )
  }

  private func sampleExport() -> HandoffExportResponse {
    HandoffExportResponse(
      summary: HandoffSummary(
        repoName: "tamok",
        remoteURL: "https://github.com/hardmax-as/tamok.git",
        sourceBranch: "feat/handoff",
        headCommit: "0123456789abcdef0123456789abcdef01234567",
        unpushedCommitCount: 2,
        uncommittedFileCount: 1,
        untrackedFileCount: 0,
        bundleBytes: 1024,
        patchBytes: 256,
        untrackedBytes: 0,
        exportedAt: Date(timeIntervalSince1970: 1_800_000_000)
      ),
      bundleRef: "refs/heads/feat/handoff",
      bundleData: Data("# v2 git bundle\n".utf8),
      uncommittedPatch: Data("--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-old\n+new\n".utf8)
    )
  }

  @Test func singlePairedHostDisablesHandoffGracefully() async throws {
    let records = MemoryRecords()
    records.items = try [makeRecord(id: "mac-a", host: "maca.example.ts.net", name: "Mac A")]
    let workspace = Workspace(
      makeTransport: { _, _ in DemoHost(profile: .laptop).transportFactory()() },
      records: records
    )
    await workspace.start(restoring: nil)

    #expect(workspace.handoffHosts.count == 1)
    #expect(!workspace.canHandOff(from: "mac-a"))
    #expect(workspace.handoffDestinations(excluding: "mac-a").isEmpty)
    #expect(workspace.makeHandoffCoordinator(for: HostSessionKey(hostId: "mac-a", sessionId: "s1")) == nil)
  }

  @Test func twoPairedHostsEnableHandoffAndTransferOnExplicitConfirm() async throws {
    let records = MemoryRecords()
    records.items = try [
      makeRecord(id: "mac-a", host: "maca.example.ts.net", name: "Mac A"),
      makeRecord(id: "linux-b", host: "linuxb.example.ts.net", name: "Linux B"),
    ]
    let workspace = Workspace(
      makeTransport: { _, _ in DemoHost(profile: .laptop).transportFactory()() },
      records: records
    )
    await workspace.start(restoring: nil)

    let macHost = try #require(workspace.host("mac-a"))
    let linuxHost = try #require(workspace.host("linux-b"))
    macHost.store.apply(.snapshot(seq: 1, sessions: [
      sampleSession(id: "zmx:s1", repoRoot: "/Users/dev/tamok", branch: "feat/handoff"),
    ]))
    macHost.store.apply(.repos(RepoCatalog(
      repos: [RepoEntry(id: "/Users/dev/tamok", name: "tamok", kind: .git)],
      asOf: Date(timeIntervalSince1970: 1_800_000_000)
    )))
    linuxHost.store.apply(.repos(RepoCatalog(
      repos: [RepoEntry(id: "/home/dev/tamok", name: "tamok", kind: .git)],
      asOf: Date(timeIntervalSince1970: 1_800_000_000)
    )))

    #expect(workspace.canHandOff(from: "mac-a"))
    #expect(workspace.canHandOff(from: "linux-b"))
    #expect(workspace.handoffDestinations(excluding: "mac-a").map { $0.id } == ["linux-b"])

    let sourceClient = InMemorySessionHandoffClient(exportResponse: sampleExport())
    let destClient = InMemorySessionHandoffClient()
    let coordinator = try #require(workspace.makeHandoffCoordinator(
      for: HostSessionKey(hostId: "mac-a", sessionId: "zmx:s1")
    ) { hostId in
      hostId == "mac-a" ? sourceClient : (hostId == "linux-b" ? destClient : nil)
    })

    #expect(coordinator.selectedDestinationId == "linux-b")
    #expect(coordinator.targetRepoPath == "/home/dev/tamok")

    await coordinator.preparePreview()
    #expect(coordinator.canConfirmHandOff)
    await coordinator.confirmHandOff()
    #expect(coordinator.phase.result?.repoPath == "/home/dev/tamok")
    #expect(coordinator.phase.result?.branch.hasPrefix("handoff/feat-handoff-") == true)

    // Worktree-level handoff helper also finds the owning paired host without eager coordinator creation.
    #expect(workspace.canHandOff(worktreePath: "/Users/dev/tamok"))
    #expect(!workspace.canHandOff(worktreePath: "/Users/dev/unknown"))
    let wtCoordinator = workspace.makeHandoffCoordinator(
      forWorktreePath: "/Users/dev/tamok", repoName: "tamok", branch: "feat/handoff"
    ) { hostId in
      hostId == "mac-a" ? sourceClient : destClient
    }
    #expect(wtCoordinator?.source.worktreePath == "/Users/dev/tamok")
    #expect(wtCoordinator?.selectedDestinationId == "linux-b")
  }
}
