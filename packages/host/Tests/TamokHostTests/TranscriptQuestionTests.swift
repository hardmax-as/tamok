import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

extension ZmxSourceTests {
  private static let questionScreen = """
  □ Approval
  │ Look over the plan.
  │ The final step needs a decision.
  │ What should happen next?
  ❯ 1. Proceed
       Follow the proposed sequence.
    2. Wait
       Leave the task paused.
    3. Type something.
    4. Chat about this
  Enter to select · ↑/↓ to navigate · Esc to cancel
  """

  private static var askTranscript: String {
    JSONTest.line(["type": "assistant", "sessionId": sessionID, "message": ["content": [
      ["type": "tool_use", "id": "ask-1", "name": "AskUserQuestion", "input": ["questions": [[
        "header": "Approval",
        "question": "Look over the plan.\nThe final step needs a decision.\nWhat should happen next?",
        "options": [
          ["label": "Proceed", "description": "Follow the proposed sequence."],
          ["label": "Wait", "description": "Leave the task paused."],
        ],
      ]]]],
    ]]])
  }

  @Test func matchingVisibleQuestionShowsTranscriptEvidenceAndAnswersVerifiedChoice() async throws {
    let world = try Self.makeWorld(claudeTranscript: Self.askTranscript, screens: ["supa-claude": Self.questionScreen])
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let card = try #require(row.pendingPermission)
    #expect(card.tool == "AskUserQuestion")
    #expect(card.question?.descriptions == ["Follow the proposed sequence.", "Leave the task paused."])
    #expect(card.question?.text.hasPrefix("Look over the plan.") == true)
    #expect(!card.requiresMacReview && row.capabilities.contains(.answerPermission))
    await #expect(throws: WireError.self) {
      try await world.source.answer(permissionID: card.id, decision: .customAnswer("two\nlines"), sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
    try await world.source.answer(permissionID: card.id, decision: .answer("Proceed"), sessionID: row.id)
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: "1")])
    // Second tap on the spent appearance writes nothing.
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.answer(permissionID: card.id, decision: .answer("Proceed"), sessionID: row.id)
    }
    #expect(world.transport.writes.count == 1)
  }

  @Test func anUnchangedQuestionRetainsItsTranscriptEvidenceDuringAProcessScanMiss() async throws {
    let processes = Mutex(true)
    let screens = ["supa-claude": Self.questionScreen]
    let world = try Self.makeWorld(claudeTranscript: Self.askTranscript, screens: screens) { request in
      if request.executable == "/bin/ps", request.arguments.first == "-axo", !processes.withLock({ $0 }) {
        return CommandResult(status: 1, stdout: Data())
      }
      return nil
    }
    defer { world.temp.cleanup() }
    let first = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let card = try #require(first.pendingPermission)
    #expect(card.question?.descriptions == ["Follow the proposed sequence.", "Leave the task paused."])
    processes.withLock { $0 = false }
    let missed = try #require(try await world.source.discover().first { $0.id == first.id })
    #expect(missed.pendingPermission == card)
    #expect(missed.capabilities.isDisjoint(with: [.sendText, .sendKeys, .answerPermission]))
    #expect(world.transport.writes.isEmpty)
  }

  @Test(arguments: ["A different first line.\nWhat should happen next?", "What should happen next?"])
  func aSharedLastLineCannotMatchTheTranscript(visible: String) async throws {
    let options = Self.questionScreen.components(separatedBy: "❯ 1.").last ?? ""
    let world = try Self.makeWorld(
      claudeTranscript: Self.askTranscript,
      screens: ["supa-claude": visible + "\n❯ 1." + options]
    )
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let card = try #require(row.pendingPermission)
    #expect(card.requiresMacReview && card.question == nil && !card.permits(.answer("Proceed")))
    #expect(!card.detail.contains("Look over the plan."))
  }

  @Test func replacingTheDialogAfterDiscoveryCannotReceiveTheOldChoice() async throws {
    let visible = Mutex(Self.questionScreen)
    let world = try Self.makeWorld(claudeTranscript: Self.askTranscript) { request in
      guard request.arguments == ["history", "supa-claude", "--screen"] else { return nil }
      return .ok(visible.withLock { $0 })
    }
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let card = try #require(row.pendingPermission)
    visible.withLock { $0 = $0.replacingOccurrences(of: "Look over the plan.", with: "Review the alternative.") }
    await #expect(throws: WireError.self) {
      try await world.source.answer(permissionID: card.id, decision: .answer("Proceed"), sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func aWrappedFinalCustomRowNeverReceivesPasteOrEnter() async throws {
    let screen = Self.questionScreen.replacingOccurrences(of: "  4. Chat about this", with: "     extra draft text")
    let world = try Self.makeWorld(claudeTranscript: Self.askTranscript, screens: ["supa-claude": screen])
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let card = try #require(row.pendingPermission)
    await #expect(throws: SourceError.self) {
      try await world.source.answer(permissionID: card.id, decision: .customAnswer(" Tomorrow "), sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func anAnsweredTranscriptQuestionCannotAuthorizeTheVisibleOptions() async throws {
    let completed = JSONTest.line([
      "type": "user",
      "message": ["content": [["type": "tool_result", "tool_use_id": "ask-1"]]],
    ])
    let world = try Self.makeWorld(
      claudeTranscript: Self.askTranscript + "\n" + completed,
      screens: ["supa-claude": Self.questionScreen]
    )
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let card = try #require(row.pendingPermission)
    #expect(card.requiresMacReview && card.question?.header == "Approval"
      && !card.permits(.customAnswer("Proceed")))
    #expect(card.detail.contains("Look over the plan.") && card.detail.contains("Leave the task paused."))
    await #expect(throws: WireError.self) {
      try await world.source.answer(permissionID: card.id, decision: .answer("Proceed"), sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
  }
}
