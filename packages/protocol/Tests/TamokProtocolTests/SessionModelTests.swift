import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionModelTests {
  @Test func decodesASeparateExplicitModelChange() throws {
    let data = Data(
      #"""
      {"setModel":{"requestId":"m1","sessionId":"fixture:docs",
      "change":{"field":"model","value":"gpt-6-sol","interrupt":false}}}
      """#
      .utf8
    )
    _ = try WireCoding.decoder().decode(ClientFrame.self, from: data)
  }

  @Test func modelAndSeparateWritesMatchGoldenFixtures() throws {
    let frames: [ClientFrame] = [
      .setModel(requestId: "m1", sessionId: "fixture:docs", change: ModelChange(field: .model, value: "gpt-6-sol")),
      .setModel(
        requestId: "e1",
        sessionId: "fixture:docs",
        change: ModelChange(field: .effort, value: "high", interrupt: true)
      ),
    ]
    var model = SessionModel(name: "gpt-6-astra", effort: "high", observedAt: GoldenFixtureTests.sampleDate)
    model.pendingChange = ModelChange(field: .model, value: "gpt-6-sol")
    try golden(frames, file: "client-set-model.v1.json")
    try golden(model, file: "session-model.v1.json")
    let old = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: "server-snapshot.v1.json"))
    if case let .snapshot(_, sessions) = try WireCoding.decoder().decode(ServerFrame.self, from: old) {
      #expect(sessions.allSatisfy { $0.model == nil })
      let enriched = sessions[0].withModel(model)
      #expect(try WireCoding.decoder()
        .decode(SessionSummary.self, from: WireCoding.encoder().encode(enriched)) == enriched)
    } else {
      Issue.record("Expected a snapshot")
    }
  }

  @Test func switchModelCapabilityHasItsOwnBitAndRoundTrips() throws {
    let others: [SessionCapabilities] = [
      .readScreen, .readTranscript, .sendText, .sendKeys, .answerPermission, .resize,
      .readTerminalHistory, .liveDraft, .park, .readTranscriptPages,
      .storeAttachmentInRepository, .sendQueuedNow,
    ]
    #expect(others.allSatisfy { $0.isDisjoint(with: .switchModel) })
    #expect(SessionCapabilities.switchModel.rawValue == 1 << 20)
    let combined: SessionCapabilities = [.sendText, .readScreen, .switchModel]
    let encoded = try WireCoding.encoder().encode(combined)
    #expect(try WireCoding.decoder().decode(SessionCapabilities.self, from: encoded) == combined)
  }

  @Test func validatesIdentifiersAndRejectsTraversalOrControlCharacters() {
    for valid in ["opus", "claude-sonnet-4-6", "gemini-4-neon-xhigh", "anthropic/claude-sonnet-4-6", "m_1.2"] {
      #expect(ModelChange.validName(valid))
      #expect(ModelChange.validStrictName(valid))
    }
    #expect(ModelChange.validName("us.anthropic.claude-3:0"))
    #expect(!ModelChange.validStrictName("us.anthropic.claude-3:0"))
    for invalid in [
      "", "a\nb", "a\rb", "a b", "a;b", "$(id)", "`id`", "x\u{1B}[201~",
      "-leading", "/leading", "trailing/", "a//b", "a/../b", "a..b", "模型",
      String(repeating: "x", count: ModelChange.maxNameBytes + 1),
    ] {
      #expect(!ModelChange.validName(invalid), "Expected validName to reject \(invalid.debugDescription)")
      #expect(!ModelChange.validStrictName(invalid), "Expected validStrictName to reject \(invalid.debugDescription)")
    }
  }

  @Test func geminiModelsEffortsAndCrossFormatMatching() {
    #expect(ModelChange.models(for: "gemini").contains("gemini-4-neon"))
    #expect(ModelChange.models(for: "gemini").contains("gemini-4-carbon"))
    #expect(ModelChange.models(for: "gemini").contains("gemini-4-hydrogen"))
    #expect(ModelChange.efforts(for: "gemini") == ["none", "low", "medium", "high", "xhigh", "max"])

    #expect(ModelChange(field: .model, value: "sonnet").matches(SessionModel(name: "claude-sonnet-4-6")))
    #expect(!ModelChange(field: .model, value: "sonnet").matches(SessionModel(name: "claude-opus-5-5")))
    #expect(ModelChange(field: .model, value: "gemini-4-neon-xhigh")
      .matches(SessionModel(name: "gemini-4-neon", effort: "xhigh")))
    #expect(!ModelChange(field: .model, value: "gemini-4-neon-xhigh")
      .matches(SessionModel(name: "gemini-4-neon", effort: "low")))
    #expect(ModelChange(field: .effort, value: "high")
      .matches(SessionModel(name: "gemini-4-neon", effort: "high")))
    #expect(!ModelChange(field: .effort, value: "high")
      .matches(SessionModel(name: "gemini-4-neon", effort: nil)))
  }

  private func golden<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    #expect(try encoded == Data(contentsOf: url))
    #expect(try WireCoding.decoder().decode(T.self, from: encoded) == value)
  }
}
