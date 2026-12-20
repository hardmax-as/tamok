import Foundation
import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Review 16: two long file names saved in the repository that differ only near the end. Under the chips each shows its
/// full destination, wrapped and never shortened, at the default and the accessibility3 text size.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct RepositoryDestinationSnapshotTests {
  static func model() -> SessionDetailModel {
    var session = SessionSummary(
      id: "s1", title: "Implement the login screen", agent: "claude", source: "zmx", cwd: "/Users/demo/dev/webshop",
      state: .idle, statusSource: .hook, updatedAt: Date(timeIntervalSince1970: 0), repoRoot: "/Users/demo/dev/webshop",
      capabilities: [.sendText, .sendKeys, .readScreen, .readTranscript, .storeAttachmentInRepository]
    )
    session.repositoryAttachmentTarget = session.cwd.map { .init(folder: $0, identity: "original") }
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(.live)
    let model = SessionDetailModel(sessionId: "s1", store: store, client: FakeHostClient())
    model.attach(name: "login-screen-design-with-the-new-header-version-1.png", data: Data(repeating: 1, count: 64))
    model.attach(name: "login-screen-design-with-the-new-header-version-2.png", data: Data(repeating: 2, count: 64))
    for attachment in model.attachments {
      model.toggleRepository(attachment.id)
    }
    model.draft = "Implement these"
    return model
  }

  @Test func longDestinationsAreShownInFull() {
    TamokSnapshot.assert(
      ComposerSnapshotTests.scene(Self.model()), named: "light-default", appearance: .light, size: .large, height: 300
    )
    TamokSnapshot.assert(
      ComposerSnapshotTests.scene(Self.model()), named: "light-accessibility3", appearance: .light,
      size: .accessibility3, height: 900
    )
  }
}
