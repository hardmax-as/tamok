import Foundation
import TamokProtocol
import Testing

/// "Switch when this turn ends": two new client frames, `SessionModel.scheduled` and `.scheduleModelSwitch`. All are
/// optional for older apps and hosts: an app sends the frames only to a session whose host advertises the capability.
@Suite(.timeLimit(.minutes(5)))
struct ModelScheduleFixtureTests {
  @Test func framesAndStateMatchGoldenFixtures() throws {
    let frames: [ClientFrame] = [
      .scheduleModelSwitch(
        requestId: "k1", sessionId: "fixture:auth", plan: ModelSwitchPlan(model: "opus", effort: "xhigh")
      ),
      .scheduleModelSwitch(requestId: "k2", sessionId: "fixture:auth", plan: ModelSwitchPlan(effort: "low")),
      .cancelModelSwitch(requestId: "c1", sessionId: "fixture:auth"),
    ]
    try golden(frames, file: "client-schedule-model-switch.v1.json")
    var model = SessionModel(name: "claude-sonnet-5-5", effort: "high", observedAt: GoldenFixtureTests.sampleDate)
    model.scheduled = ScheduledModelSwitch(
      plan: ModelSwitchPlan(model: "opus", effort: "xhigh"),
      scheduledAt: GoldenFixtureTests.sampleDate,
      expiresAt: GoldenFixtureTests.sampleDate.addingTimeInterval(ScheduledModelSwitch.lifetime),
      status: .waiting
    )
    try golden(model, file: "session-model-scheduled.v1.json")
    // The fixture from before the field still decodes.
    let old = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: "session-model.v1.json"))
    #expect(try WireCoding.decoder().decode(SessionModel.self, from: old).scheduled == nil)
  }

  @Test func planOrderSummaryAndCapability() {
    #expect(ModelSwitchPlan(model: "opus", effort: "xhigh").changes == [
      ModelChange(field: .model, value: "opus"), ModelChange(field: .effort, value: "xhigh"),
    ])
    #expect(ModelSwitchPlan(model: "opus", effort: "xhigh").summary == "opus · xhigh")
    #expect(ModelSwitchPlan(effort: "low").summary == "low effort")
    #expect(ModelSwitchPlan().isEmpty)
    #expect(SessionCapabilities.scheduleModelSwitch.rawValue == 1 << 23)
    #expect(SessionCapabilities.scheduleModelSwitch.isDisjoint(with: [.switchModel, .closeSession, .sendText]))
  }

  @Test func aStatusFromANewerHostReadsAsDroppedAndLongMessagesAreCapped() throws {
    let json = #"""
    {"plan":{"model":"opus"},"scheduledAt":"2026-11-27T16:00:00Z","expiresAt":"2026-11-27T16:15:00Z",
    "status":"paused"}
    """#
    let decoded = try WireCoding.decoder().decode(ScheduledModelSwitch.self, from: Data(json.utf8))
    #expect(decoded.status == .dropped)
    #expect(!decoded.isOpen)
    let long = ScheduledModelSwitch(
      plan: ModelSwitchPlan(model: "opus"), scheduledAt: .now, expiresAt: .now, status: .dropped,
      message: String(repeating: "x", count: 500)
    )
    #expect(long.message?.count == ScheduledModelSwitch.maxMessageCharacters)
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
