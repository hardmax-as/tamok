import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

extension SessionDetailModelTests {
  @Test func allowAnswersTheShownPermission() async {
    let (model, client) = make()
    await model.allow(Self.permission)
    #expect(client.calls == [.answer("p1", .allow, "s1")])
  }

  @Test func chatAllowCannotAnswerAReplacementBeforeSubmission() async throws {
    let (model, client) = make()
    var session = try #require(model.session)
    let displayed = try #require(session.pendingPermission)
    let tapped = Task { @MainActor in await model.allow(displayed) }
    var replacement = displayed
    replacement.id = "p2"
    session.pendingPermission = replacement
    model.store.apply(.sessionUpdated(seq: 2, session: session))
    await tapped.value
    #expect(model.session?.pendingPermission?.id == "p2")
    #expect(client.calls.isEmpty)
    await model.allow(replacement)
    #expect(client.calls == [.answer("p2", .allow, "s1")])
  }

  @Test(arguments: [false, nil] as [Bool?])
  func incompleteAndLegacyApprovalsStillPermitDenial(complete: Bool?) async {
    var request = Self.permission
    request.evidenceComplete = complete
    let (model, client) = make(permission: request)
    #expect(request.requiresMacReview)
    await model.allow(request)
    #expect(client.calls.isEmpty)
    model.requestDeny(request)
    await model.confirmDeny()
    #expect(client.calls == [.answer("p1", .deny(message: nil), "s1")])
  }

  @Test func aClientSideCapAlsoRequiresMacReview() async throws {
    var source = Self.permission
    source.detail = String(repeating: "x", count: WireLimits.maxTextCharacters + 1)
    let (model, client) = make(permission: source)
    let shown = try #require(model.session?.pendingPermission)
    #expect(shown.detail.count == WireLimits.maxTextCharacters && shown.evidenceComplete == false)
    await model.allow(shown)
    #expect(client.calls.isEmpty)
  }

  @Test func openingAnIncompleteApprovalStartsALiveTerminalWithoutSendingInput() async {
    var incomplete = Self.permission
    incomplete.evidenceComplete = false
    let (model, client) = make(permission: incomplete)
    let previous = model.terminalReviewID
    model.openLiveApprovalTerminal()
    #expect(!model.showsQuickKeys && !model.canCompose)
    await model.sendKey(.enter)
    #expect(model.mode == .terminal && model.terminalReviewID != previous)
    #expect(client.calls.isEmpty)
  }

  @Test func aPagedAllowRequiresTheSameReviewedAppearance() async throws {
    let bytes = Data("last hunk".utf8)
    var request = Self.permission
    request.pages = ApprovalEvidence(bytes)
    request.evidenceComplete = false
    let (model, client) = make(permission: request)
    await model.allow(request)
    #expect(client.calls.isEmpty)
    let reviewed = try #require(ReviewedApproval(request: request, bytes: bytes))
    await model.answer(reviewed, decision: .allow)
    #expect(client.calls == [.answer(reviewed.permissionID, .allow, "s1")])
    var row = try #require(model.session)
    request.id = "replacement"
    row.pendingPermission = request
    model.store.apply(.sessionUpdated(seq: 2, session: row))
    await model.answer(reviewed, decision: .allow)
    #expect(client.calls.count == 1)
  }

  @Test func denyNeedsConfirmationAndCarriesTheMessage() async {
    let (model, client) = make()
    model.requestDeny(Self.permission)
    #expect(model.denyCandidate == Self.permission)
    #expect(client.calls.isEmpty)
    model.denyMessage = "  use pnpm instead "
    await model.confirmDeny()
    #expect(client.calls == [.answer("p1", .deny(message: "use pnpm instead"), "s1")])
    #expect(model.denyCandidate == nil)
  }

  @Test func cancelledDenySendsNothing() async {
    let (model, client) = make()
    model.requestDeny(Self.permission)
    model.cancelDeny()
    await model.confirmDeny()
    #expect(client.calls.isEmpty)
  }

  @Test func emptyDenyMessageIsSentAsNoMessage() async {
    let (model, client) = make()
    model.requestDeny(Self.permission)
    await model.confirmDeny()
    #expect(client.calls == [.answer("p1", .deny(message: nil), "s1")])
  }

  @Test func questionIsAnsweredWithTheChosenText() async {
    let (model, client) = make(permission: Self.question)
    await model.allow(Self.question)
    #expect(client.calls.isEmpty)
    await model.choose("B", for: Self.question)
    #expect(client.calls == [.answer("q1", .answer("B"), "s1")])
  }

  @Test(arguments: [true, false, nil] as [Bool?])
  func screenQuestionsGateByEvidenceAndAllowLiveTerminalReview(complete: Bool?) async {
    var request = Self.question
    request.tool = "Screen"
    request.choices = ["Yes", "Always allow", "No"]
    request.evidenceComplete = complete
    request.refusalChoice = complete == nil ? nil : "No"
    let (model, client) = make(permission: request)
    // Standing choices are never permitted on a screen-parsed prompt.
    await model.choose("Always allow", for: request)
    #expect(client.calls.isEmpty)
    // Single-use "Yes" in Chat requires complete inline evidence.
    await model.choose("Yes", for: request)
    #expect(client.calls == (complete == true ? [.answer(request.id, .answer("Yes"), "s1")] : []))
    // Refusal works whenever recognized.
    await model.choose("No", for: request)
    switch complete {
    case true:
      #expect(client.calls == [.answer(request.id, .answer("Yes"), "s1"), .answer(request.id, .answer("No"), "s1")])
    case false:
      #expect(client.calls == [.answer(request.id, .answer("No"), "s1")])
    case nil:
      #expect(client.calls.isEmpty)
    }
  }

  @Test func incompleteScreenQuestionCanBeApprovedFromLiveTerminalAfterScreenArrives() async {
    var request = Self.question
    request.tool = "Screen"
    request.choices = ["Yes", "Yes, and don't ask again for this command", "No"]
    request.evidenceComplete = false
    request.refusalChoice = "No"
    let (model, client) = make(permission: request)
    model.mode = .terminal
    // No live screen received yet: cannot approve.
    await model.chooseFromLiveTerminal("Yes", for: request)
    #expect(client.calls.isEmpty)
    // Once live screen is visible, single-use Yes sends the live-terminal reviewed ID, while standing choices stay
    // blocked.
    model.store.apply(.screen(ScreenSnapshot(
      sessionId: "s1",
      columns: 80,
      rows: 24,
      vt: "Do you want to proceed?\n❯ 1. Yes\n  2. No\n",
      capturedAt: Date()
    )))
    await model.chooseFromLiveTerminal("Yes, and don't ask again for this command", for: request)
    #expect(client.calls.isEmpty)
    await model.chooseFromLiveTerminal("Yes", for: request)
    #expect(client.calls == [.answer(request.liveTerminalReviewedID, .answer("Yes"), "s1")])
    await model.chooseFromLiveTerminal("No", for: request)
    #expect(client.calls.last == .answer(request.id, .answer("No"), "s1"))
  }

  @Test func noAnswerWithoutTheCapability() async {
    let (model, client) = make(capabilities: [.sendText])
    #expect(!model.canAnswer)
    await model.allow(Self.permission)
    #expect(client.calls.isEmpty)
  }

  @Test func permissionWaitWithoutACardKeepsTerminalInspectionAvailable() async {
    let (model, client) = make(
      capabilities: [.readScreen, .sendKeys, .sendText, .liveDraft],
      permission: nil,
      state: .needsYou(reason: .permission)
    )
    model.mode = .terminal
    model.editDraft("1")
    #expect(model.capabilities.contains(.readScreen))
    #expect(!model.showsQuickKeys && !model.canSend && !model.canMirror)
    await model.paste(["1"])
    await model.sendKey(.enter)
    await model.send()
    #expect(client.calls.isEmpty)
  }
}
