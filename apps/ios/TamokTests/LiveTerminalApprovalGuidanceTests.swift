import Foundation
@testable import Tamok
import TamokProtocol
import Testing

@Suite("LiveTerminalApprovalGuidance")
struct LiveTerminalApprovalGuidanceTests {
  private static let now = Date(timeIntervalSince1970: 1_797_700_000)

  @Test func codexHookTrustPromptOffersAllThreeChoicesVerticallyWithGuidance() {
    let permission = PermissionRequest(
      id: "screen-hooks",
      kind: .question,
      tool: "Screen",
      summary: "Hooks can run outside the sandbox after you trust them.",
      detail: "Open the live terminal to inspect this request.",
      choices: [
        "Review hooks",
        "Trust all and continue",
        "Continue without trusting (hooks won't run)",
      ],
      evidenceComplete: false,
      askedAt: Self.now
    )

    let choices = TerminalApprovalGuidance.answerableChoices(for: permission)
    #expect(choices.map(\.index) == [0, 1, 2])
    #expect(choices.map(\.choice) == permission.choices)
    #expect(!TerminalApprovalGuidance.hasBlockedStandingChoices(for: permission))
    #expect(TerminalApprovalGuidance.prefersVerticalLayout(for: choices))
    #expect(
      TerminalApprovalGuidance.instructionText(for: permission)
        == "Inspect the screen above, then tap an option below to send its number."
    )
  }

  @Test func mixedStandingPermissionPromptExcludesAlwaysAllowAndExplains() {
    let permission = PermissionRequest(
      id: "screen-bash",
      kind: .question,
      tool: "Screen",
      summary: "Do you want to proceed?",
      detail: "Open the live terminal to inspect this request.",
      choices: [
        "Yes",
        "Yes, and don't ask again for similar commands",
        "No",
      ],
      evidenceComplete: false,
      refusalChoice: "No",
      askedAt: Self.now
    )

    let choices = TerminalApprovalGuidance.answerableChoices(for: permission)
    #expect(choices.map(\.index) == [0, 2])
    #expect(choices.map(\.choice) == ["Yes", "No"])
    #expect(TerminalApprovalGuidance.hasBlockedStandingChoices(for: permission))
    #expect(
      TerminalApprovalGuidance.instructionText(for: permission)
        == "Inspect the screen above, then tap a choice below. Always-allow choices stay on your Mac."
    )
  }

  @Test func standingOnlyPromptGuidesUserToMacOrKeys() {
    let permission = PermissionRequest(
      id: "screen-standing-only",
      kind: .question,
      tool: "Screen",
      summary: "Allow all edits for this session?",
      detail: "Open the live terminal to inspect this request.",
      choices: [
        "Always allow",
        "Allow for this session",
      ],
      evidenceComplete: false,
      askedAt: Self.now
    )

    #expect(TerminalApprovalGuidance.answerableChoices(for: permission).isEmpty)
    #expect(TerminalApprovalGuidance.hasBlockedStandingChoices(for: permission))
    #expect(
      TerminalApprovalGuidance.instructionText(for: permission)
        == "Standing permissions can't be approved from iPhone. Answer on your Mac, or open Keys to send Esc."
    )
  }

  @Test func fourShortChoicesStayHorizontalWhileLongChoicesStackVertically() {
    let short = [
      TerminalApprovalGuidance.ChoiceItem(index: 0, choice: "Yes"),
      TerminalApprovalGuidance.ChoiceItem(index: 1, choice: "No"),
      TerminalApprovalGuidance.ChoiceItem(index: 2, choice: "Skip"),
      TerminalApprovalGuidance.ChoiceItem(index: 3, choice: "Help"),
    ]
    #expect(!TerminalApprovalGuidance.prefersVerticalLayout(for: short))

    let long = [
      TerminalApprovalGuidance.ChoiceItem(index: 0, choice: "Yes"),
      TerminalApprovalGuidance.ChoiceItem(index: 1, choice: "No"),
      TerminalApprovalGuidance.ChoiceItem(index: 2, choice: "Skip"),
      TerminalApprovalGuidance.ChoiceItem(index: 3, choice: "Continue without trusting (hooks won't run)"),
    ]
    #expect(TerminalApprovalGuidance.prefersVerticalLayout(for: long))
  }
}
