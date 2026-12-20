import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct QuestionCardSnapshotTests {
  @Test(arguments: BetaReviewSnapshotTests.Phone.allCases)
  func threeLineQuestion(phone: BetaReviewSnapshotTests.Phone) {
    assertQuestion(phone: phone, canAnswer: true, name: phone.rawValue)
  }

  @Test func disconnectedQuestionStillShowsEveryOptionDescription() {
    assertQuestion(phone: .proMax, canAnswer: false, name: "offline")
  }

  private func assertQuestion(
    phone: BetaReviewSnapshotTests.Phone,
    canAnswer: Bool,
    name: String,
    testName: String = #function
  ) {
    let question = PermissionRequest.Question(
      header: "Approval",
      text: "The review is complete.\nThe last step needs your input.\nHow should the session continue?",
      descriptions: ["Apply the reviewed changes.", "Keep the current settings.", "Review the change together."],
      offersChat: true
    )
    let permission = PermissionRequest(
      id: "three-lines", kind: .question, tool: "AskUserQuestion", summary: "The review is complete.",
      detail: question.text, choices: ["Proceed", "Wait", "Discuss"], evidenceComplete: true, question: question,
      askedAt: Date(timeIntervalSince1970: 0)
    )
    TamokSnapshot.assert(
      ApprovalCard(
        permission: permission,
        agent: "claude",
        canAnswer: canAnswer,
        isAnswering: false,
        allow: {},
        deny: {},
        choose: { _ in }
      )
      .padding(12).frame(maxHeight: .infinity, alignment: .top),
      named: name, appearance: .dark, width: phone.width, height: phone.height, testName: testName
    )
  }
}
