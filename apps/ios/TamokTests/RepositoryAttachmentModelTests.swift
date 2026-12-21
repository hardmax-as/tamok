import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The composer's "Save in the repository" switch on one attachment.
@Suite(.timeLimit(.minutes(5)))
struct RepositoryAttachmentModelTests {
  @Test func theProposedPathIsInAnAttachmentsFolderAndCannotLeaveIt() {
    let photo = PendingAttachment(name: "IMG_0042.jpg", data: Data([1]), isImage: true)
    #expect(photo.repositoryPath == nil, "the host's own folder unless the user chooses")
    #expect(photo.proposedRepositoryPath == "attachments/IMG_0042.jpg")
    let odd = PendingAttachment(name: "a/../b.png", data: Data([1]), isImage: true)
    #expect(odd.proposedRepositoryPath == "attachments/a-..-b.png", "a slash in a name never makes a folder")
  }

  private func session(cwd: String?) -> SessionSummary {
    var result = SessionSummary(
      id: "s1", title: "Session", agent: "claude", source: "zmx", cwd: cwd, state: .idle, statusSource: .hook,
      updatedAt: Date(), repoRoot: cwd, capabilities: [.sendText, .storeAttachmentInRepository]
    )
    result.repositoryAttachmentTarget = cwd.map { .init(folder: $0, identity: "original") }
    return result
  }

  /// Review 16: the choice is bound to the folder the user saw, so the host can refuse once the session moved.
  @Test func theChoiceKeepsTheFolderTheUserSawAfterTheSessionMoves() throws {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session(cwd: "/Users/me/dev/app")]))
    store.setConnection(.live)
    let model = SessionDetailModel(sessionId: "s1", store: store, client: FakeHostClient())
    model.attach(name: "design.png", data: Data([1]))
    let id = try #require(model.attachments.first?.id)
    model.toggleRepository(id)
    #expect(model.attachments.first?.repositoryPath == "attachments/design.png")
    #expect(model.attachments.first?.repositoryFolder == "/Users/me/dev/app")

    var replacement = session(cwd: "/Users/me/dev/app")
    replacement.repositoryAttachmentTarget = .init(folder: "/Users/me/dev/app", identity: "replacement")
    store.apply(.snapshot(seq: 2, sessions: [replacement]))
    #expect(model.attachments.first?.repositoryTarget?.identity == "original")
    store.apply(.snapshot(seq: 3, sessions: [session(cwd: "/Users/me/dev/other")]))
    #expect(model.attachments.first?.repositoryFolder == "/Users/me/dev/app", "the host compares this folder")
    model.toggleRepository(id)
    #expect(model.attachments.first?.repositoryPath == nil && model.attachments.first?.repositoryFolder == nil)
  }

  @Test func theFullDestinationIsShownBeforeSend() {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session(cwd: "/Users/me/dev/app")]))
    let model = SessionDetailModel(sessionId: "s1", store: store, client: FakeHostClient())
    model.attach(name: "a-very-long-design-name-that-differs-only-near-the-end-v1.png", data: Data([1]))
    #expect(model.attachments[0].repositoryDestination == nil)
    model.toggleRepository(model.attachments[0].id)
    #expect(model.attachments[0].repositoryDestination
      == "/Users/me/dev/app/attachments/a-very-long-design-name-that-differs-only-near-the-end-v1.png")
  }

  /// Review 16: after a lost save reply the repeated save must name the same operation, so the host answers with the
  /// first
  /// result instead of colliding with the file it already wrote.
  @Test func aRepeatedSaveNamesTheSameOperation() async throws {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session(cwd: "/Users/me/dev/app")]))
    store.setConnection(.live)
    let client = FakeHostClient()
    client.storeErrors = [.notConnected]
    let model = SessionDetailModel(sessionId: "s1", store: store, client: client)
    model.attach(name: "design.png", data: Data([1]))
    let id = try #require(model.attachments.first?.id)
    model.toggleRepository(id)
    model.draft = "Implement this"
    await model.send()
    #expect(model.outbox.first?.state == .delivered, "the send repeats the save by itself")
    let operations = client.calls.compactMap { call -> String? in
      if case let .store(_, _, operation) = call {
        operation
      } else {
        nil
      }
    }
    #expect(operations == [id.uuidString, id.uuidString])
    #expect(client.uploadedBytes.count == 1, "only the save is repeated")
  }

  @Test func anOlderHostAdvertisingOnlyPathBasedSavesOffersNoDestination() {
    var old = session(cwd: "/Users/me/dev/app")
    old.repositoryAttachmentTarget = nil
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [old]))
    let model = SessionDetailModel(sessionId: "s1", store: store, client: FakeHostClient())
    model.attach(name: "design.png", data: Data([1]))
    model.toggleRepository(model.attachments[0].id)
    #expect(!model.canSaveAttachmentsInRepository)
    #expect(model.attachments[0].repositoryDestination == nil)
  }

  @Test func aSessionWithoutAFolderOffersNoChoice() {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session(cwd: nil)]))
    let model = SessionDetailModel(sessionId: "s1", store: store, client: FakeHostClient())
    model.attach(name: "design.png", data: Data([1]))
    model.toggleRepository(model.attachments[0].id)
    #expect(model.attachments[0].repositoryPath == nil)
  }
}
