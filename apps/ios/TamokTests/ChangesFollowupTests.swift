import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The Changes tab's "Whole PR" view (TAM-54): it reads only when shown, says why it cannot, and its texts.
@Suite(.timeLimit(.minutes(5)))
struct WholePullRequestModelTests {
  func make() -> ChangesModelTests.Harness {
    let store = HostStore()
    store.setConnection(.live)
    let client = ChangesRecordingClient(store: store)
    return ChangesModelTests.Harness(
      model: ChangesModel(sessionId: "s1", store: store, client: client), store: store, client: client
    )
  }

  static func diff(files: Int = 2, commits: Int = 3, truncated: Bool = false, total: Int? = nil) -> BranchDiff {
    BranchDiff(
      sessionId: "s1", branch: "feat/x", baseRef: "origin/main", mergeBase: "9c41e07d2b6a", commits: commits,
      files: (0 ..< files).map { index in
        BranchDiffFile(file: ChangedFile(path: "f\(index).swift", status: .modified), lines: [])
      },
      totalFiles: total, truncated: truncated, capturedAt: Date()
    )
  }

  @Test func theWorkingTreeIsTheDefaultAndTheWholePrIsReadOnlyWhenAsked() async {
    let harness = make()
    let (model, store, client) = (harness.model, harness.store, harness.client)
    #expect(model.scope == .workingTree)
    #expect(model.isLoadingBranchDiff)
    await model.load()
    #expect(client.calls == [.readChanges("s1")], "the whole PR is not read before it is shown")
    model.scope = .wholePR
    await model.loadBranchDiff()
    #expect(client.calls.last == .readBranchDiff("s1"))
    #expect(!model.isLoadingBranchDiff)
    store.apply(.branchDiff(Self.diff()))
    #expect(model.branchDiff?.files.count == 2)
    #expect(model.branchDiffError == nil)
  }

  @Test func aRefusalIsShownAsTheHostSaysIt() async {
    let harness = make()
    let (model, client) = (harness.model, harness.client)
    let message = "This is the default branch: there is no pull request to compare it with."
    client.nextError = .server(WireError(code: .refused, message: message))
    await model.loadBranchDiff()
    #expect(model.branchDiffError == message)
    client.nextError = .server(WireError(code: .notSupported, message: "unknown frame"))
    await model.loadBranchDiff()
    #expect(model.branchDiffError == "This host can't show changes yet. Update tamok-host on the Mac.")
  }

  @Test func texts() {
    #expect(ChangesStyle.wholePullRequestBase(Self.diff()) == "feat/x → origin/main")
    #expect(ChangesStyle.wholePullRequestSummary(Self.diff()) == "3 commits · 2 files since 9c41e07d2b6a")
    #expect(ChangesStyle.wholePullRequestSummary(Self.diff(files: 1, commits: 1))
      == "1 commit · 1 file since 9c41e07d2b6a")
    #expect(ChangesStyle.wholePullRequestSummary(Self.diff(files: 0, commits: 0)) == "No commits since 9c41e07d2b6a")
    #expect(ChangesStyle.wholePullRequestSummary(Self.diff(files: 300, total: 412))
      == "3 commits · 300 of 412 files since 9c41e07d2b6a")
    var detached = Self.diff()
    detached.branch = nil
    #expect(ChangesStyle.wholePullRequestBase(detached) == "HEAD → origin/main")
  }
}

/// An approval is never hidden (TAM-54): Terminal and Changes show the compact banner, Chat the full card, and the
/// banner's buttons do exactly what the card's do.
@Suite(.timeLimit(.minutes(5)))
struct ApprovalBannerTests {
  @Test func theBannerShowsOutsideChatWhileAPermissionWaits() {
    let (model, _) = SessionDetailModelTests().make()
    #expect(!model.showsApprovalBanner, "Chat shows the full card")
    model.mode = .terminal
    #expect(model.showsApprovalBanner)
    model.mode = .changes
    #expect(model.showsApprovalBanner)
    let (idle, _) = SessionDetailModelTests().make(permission: nil)
    idle.mode = .changes
    #expect(!idle.showsApprovalBanner)
  }

  @Test func allowAndDenyFromTheBannerAreTheCardsAnswers() async {
    let (model, client) = SessionDetailModelTests().make()
    model.mode = .changes
    await model.allow(SessionDetailModelTests.permission)
    #expect(client.calls == [.answer("p1", .allow, "s1")])
    model.requestDeny(SessionDetailModelTests.permission)
    #expect(client.calls.count == 1, "Deny asks first, as on the card")
    await model.confirmDeny()
    #expect(client.calls.last == .answer("p1", .deny(message: nil), "s1"))
    #expect(model.mode == .changes, "answering keeps the tab")
  }

  @Test func aQuestionOpensTheCardInChat() {
    let (model, _) = SessionDetailModelTests().make(permission: SessionDetailModelTests.question)
    model.mode = .terminal
    #expect(model.showsApprovalBanner)
    model.openApprovalInChat()
    #expect(model.mode == .chat)
    #expect(!model.showsApprovalBanner)
  }

  @Test func bannerTexts() {
    #expect(ApprovalBanner.title(SessionDetailModelTests.permission, agent: "claude") == "Needs approval: Bash")
    #expect(ApprovalBanner.title(SessionDetailModelTests.question, agent: "claude") == "Claude asks a question")
  }
}
