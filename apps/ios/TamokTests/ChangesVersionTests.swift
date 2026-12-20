import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Commit what you saw: a tick covers the version of the file the user ticked. A file that changes loses its tick
/// with a note, Commit sends the ticked versions to a host that sends them, and the result names the new commit.
@Suite(.timeLimit(.minutes(5)))
struct ChangesVersionTests {
  private func changes(_ versions: [String: String], head: CommitSummary? = nil) -> WorktreeChanges {
    WorktreeChanges(
      sessionId: "s1", branch: "feat/x",
      files: versions.keys.sorted().map { ChangedFile(path: $0, status: .modified, version: versions[$0]) },
      head: head, capturedAt: Date()
    )
  }

  private struct Harness {
    let model: ChangesModel
    let store: HostStore
    let client: ChangesRecordingClient
  }

  private func make(_ versions: [String: String]) -> Harness {
    let store = HostStore()
    store.setConnection(.live)
    store.apply(.changes(changes(versions, head: CommitSummary(hash: "1111111", subject: "before"))))
    let client = ChangesRecordingClient(store: store)
    return Harness(model: ChangesModel(sessionId: "s1", store: store, client: client), store: store, client: client)
  }

  @Test func commitSendsTheTickedVersionsAndNamesTheNewCommit() async {
    let harness = make(["a.swift": "v1", "b.swift": "v7"])
    let model = harness.model
    let client = harness.client
    client.afterCommit = changes(["b.swift": "v7"], head: CommitSummary(hash: "4f2a9c1", subject: "fix: \u{1B}[31ma"))
    model.toggle("a.swift")
    model.message = "fix: a"
    await model.requestCommit()
    #expect(client.calls == [.commitFiles("fix: a", [CommitFile(path: "a.swift", version: "v1")], false)])
    #expect(model.lastResult == "Committed 1 file as 4f2a9c1: fix: a", "the subject is shown as plain text")
  }

  @Test func aTickedFileThatChangesLosesItsTickWithANote() async {
    let harness = make(["a.swift": "v1", "b.swift": "v1"])
    let model = harness.model
    let client = harness.client
    let store = harness.store
    model.toggle("a.swift")
    model.toggle("b.swift")
    store.apply(.changes(changes(["a.swift": "v2", "b.swift": "v1"])))
    await model.load()
    #expect(model.tickedPaths == ["b.swift"])
    #expect(model.untickedNote?.hasPrefix("a.swift changed since you ticked it") == true)
    model.toggle("a.swift")
    #expect(model.untickedNote == nil, "ticking again clears the note")
    model.message = "m"
    await model.requestCommit()
    #expect(client.calls.last == .commitFiles(
      "m", [CommitFile(path: "a.swift", version: "v2"), CommitFile(path: "b.swift", version: "v1")], false
    ))
  }

  @Test func anOlderHostWithoutVersionsGetsThePathsAlone() async {
    let store = HostStore()
    store.setConnection(.live)
    store.apply(.changes(WorktreeChanges(
      sessionId: "s1", branch: "feat/x", files: [ChangedFile(path: "a.swift", status: .modified)], capturedAt: Date()
    )))
    let client = ChangesRecordingClient(store: store)
    let model = ChangesModel(sessionId: "s1", store: store, client: client)
    model.toggle("a.swift")
    model.message = "m"
    await model.requestCommit()
    #expect(client.calls == [.commit("m", ["a.swift"], false)])
    #expect(model.lastResult == "Committed 1 file")
  }

  @Test func theResultNamesOnlyANewCommit() {
    let head = CommitSummary(hash: "4f2a9c1", subject: "fix: a")
    #expect(ChangesModel.result(files: 2, head: head, before: nil) == "Committed 2 files as 4f2a9c1: fix: a")
    #expect(ChangesModel.result(files: 2, head: head, before: head) == "Committed 2 files")
    #expect(ChangesModel.result(files: 1, head: nil, before: nil) == "Committed 1 file")
    let bare = CommitSummary(hash: "4f2a9c1", subject: "")
    #expect(ChangesModel.result(files: 1, head: bare, before: nil) == "Committed 1 file as 4f2a9c1")
  }
}
