import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct QuestionFrameBudgetTests {
  private func question(_ text: String) -> PermissionRequest {
    ClaudePermissionHook(
      sessionID: "s",
      cwd: nil,
      toolName: "AskUserQuestion",
      toolInput: .object(["questions": .array([.object([
        "question": .string(text),
        "options": .array([.object([
          "label": .string("Later"),
          "description": .string("Tomorrow"),
        ])]),
      ])])])
    ).permissionRequest(id: "p", askedAt: Date(timeIntervalSince1970: 0))
  }

  private func row(_ id: String, card: PermissionRequest) -> SessionSummary {
    SessionSummary(
      id: id,
      title: id,
      agent: "claude",
      source: "hooks",
      cwd: nil,
      state: .needsYou(reason: .question),
      statusSource: .hook,
      updatedAt: card.askedAt,
      pendingPermission: card
    )
  }

  @Test func multibyteCopiesAreBudgetedTogether() throws {
    let text = String(repeating: "e" + String(repeating: "\u{301}", count: 8), count: 9000)
    let card = question(text)
    #expect(card.requiresMacReview && card.question == nil && card.choices.isEmpty)
    let size = try WireCoding.wireEncoder().encode(ServerFrame.sessionUpdated(seq: .max, session: row("s", card: card)))
      .count
    #expect(size < WireLimits.maxFrameBytes)
  }

  @Test func aQuestionCollapsedForTheWireCannotReuseItsPagedReview() {
    var card = question("Continue with the changes?")
    let pages = ApprovalEvidence(Data("complete question".utf8))
    card.pages = pages
    card.evidenceComplete = false
    #expect(card.permits(.answer("Later"), reviewedDigest: pages.digest))
    let compact = card.terminalReview
    #expect(compact.pages == nil && compact.choices.isEmpty)
    #expect(!compact.permits(.answer("Later"), reviewedDigest: pages.digest))
    #expect(!compact.permits(.customAnswer("Tomorrow"), reviewedDigest: pages.digest))
    #expect(compact.permits(.deny(message: nil)))
  }

  @Test func multipleQuestionsFitTheReconnectSnapshotAndUpdates() throws {
    let card = question(String(repeating: "界", count: 8000))
    #expect(!card.requiresMacReview)
    var rows = Dictionary(uniqueKeysWithValues: (0 ..< 9).map { (String($0), row(String($0), card: card)) })
    let encoder = WireCoding.wireEncoder()
    func snapshot(_ rows: [String: SessionSummary]) throws -> Int {
      try encoder.encode(ServerFrame.snapshot(seq: .max, sessions: Array(rows.values))).count
    }
    #expect(try snapshot(rows) > WireLimits.maxFrameBytes)
    SessionRegistry.fitQuestions(&rows)
    #expect(rows.count == 9 && rows.values.contains { $0.pendingPermission?.requiresMacReview == false })
    #expect(try snapshot(rows) <= WireLimits.maxFrameBytes)
    for row in rows.values {
      #expect(try encoder.encode(ServerFrame.sessionUpdated(seq: .max, session: row)).count <= WireLimits.maxFrameBytes)
    }
  }
}
