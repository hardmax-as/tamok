import Foundation
@testable import Tamok
@testable import TamokClient
import TamokProtocol
import Testing

/// The one-page model and effort sheet (`ModelSheetPolicy`): what one tap sends, and when.
@Suite(.timeLimit(.minutes(5)))
struct ModelPickerPolicyTests {
  private static let ready: SessionCapabilities = [.readScreen, .readTranscript, .sendText, .sendKeys, .switchModel]

  // MARK: Gating

  @Test(arguments: ["claude", "gemini"])
  func idleOrWaitingSessionWithSwitchModelSwitchesNow(_ agent: String) {
    let target = agent == "claude" ? "haiku" : "gemini-4-carbon"
    for state in [SessionState.idle, .needsYou(reason: .input)] {
      let policy = evaluate(session(agent, state, Self.ready), model: target)
      #expect(policy.primary == .switchNow)
      #expect(policy.secondary == .none)
      #expect(policy.readOnlyMessage == nil)
      #expect(!policy.offersAfterTurn)
    }
  }

  /// The owner's case (1 Jan 2027): a host that does not advertise `.switchModel` (it would refuse) must never get a
  /// switch from the sheet, whatever the state says.
  @Test(arguments: ["claude", "gemini"])
  func withoutSwitchModelNothingIsSentEvenWhenIdle(_ agent: String) {
    let target = agent == "claude" ? "opus" : "gemini-4-carbon"
    let policy = evaluate(session(agent, .needsYou(reason: .input), [.readScreen, .sendText]), model: target)
    #expect(!policy.canSwitch)
    #expect(policy.secondary == .none)
    #expect(policy.readOnlyMessage != nil)
  }

  @Test(arguments: ["claude", "gemini"])
  func permissionAndReadOnlyBlock(_ agent: String) {
    var prompt = session(agent, .needsYou(reason: .permission), Self.ready.union(.scheduleModelSwitch))
    prompt.pendingPermission = PermissionRequest(
      id: "p1", kind: .toolUse, tool: "Bash", summary: "Run tests", detail: "swift test", askedAt: Date()
    )
    let blocked = evaluate(prompt, model: "opus")
    #expect(!blocked.canSwitch && !blocked.offersAfterTurn)
    #expect(blocked.readOnlyMessage?.contains("pending request") == true)

    let readOnly = evaluate(session(agent, .idle, [.readScreen, .readTranscript, .scheduleModelSwitch]), effort: "low")
    #expect(!readOnly.canSwitch && !readOnly.offersAfterTurn)
    #expect(readOnly.readOnlyMessage?.contains("read-only") == true)
  }

  // MARK: Combined selection

  @Test func onlyModelOnlyEffortBothAndNothingChanged() {
    var row = session("claude", .idle, Self.ready)
    row.model = SessionModel(name: "claude-sonnet-5-5", effort: "high")
    let onlyModel = evaluate(row, model: "opus")
    #expect(onlyModel.plan == ModelSwitchPlan(model: "opus"))
    let onlyEffort = evaluate(row, effort: "xhigh")
    #expect(onlyEffort.plan == ModelSwitchPlan(effort: "xhigh"))
    let both = evaluate(row, model: "opus", effort: "xhigh")
    #expect(both.plan == ModelSwitchPlan(model: "opus", effort: "xhigh"))
    #expect(both.plan.changes.map(\.field) == [.model, .effort])
    #expect(both.primary == .switchNow)

    // The running model, its alias row (marked Current) and the current effort are not changes.
    #expect(evaluate(row, model: "sonnet", effort: "high").plan.isEmpty)
    let unchanged = evaluate(row, model: "claude-sonnet-5-5", effort: "high")
    #expect(unchanged.plan.isEmpty)
    #expect(!unchanged.canSwitch)
    #expect(!evaluate(row).canSwitch)
    // Only the part that differs is sent.
    #expect(evaluate(row, model: "claude-sonnet-5-5", effort: "low").plan == ModelSwitchPlan(effort: "low"))
    // Typed under "Other…", the alias is compared exactly: it moves off an older or 1M-context variant.
    #expect(evaluate(row, model: "sonnet", custom: true).plan == ModelSwitchPlan(model: "sonnet"))
    #expect(evaluate(row, model: "claude-sonnet-5-5", custom: true).plan.isEmpty)
  }

  /// Codex selects the new model's default effort, so an effort picked together with a model is always sent.
  @Test func codexKeepsAnEffortPickedWithANewModel() {
    var row = session("codex", .idle, [.sendText])
    row.model = SessionModel(name: "gpt-6-astra", effort: "xhigh")
    #expect(evaluate(row, model: "gpt-6-sol", effort: "xhigh").plan == ModelSwitchPlan(
      model: "gpt-6-sol",
      effort: "xhigh"
    ))
    #expect(evaluate(row, effort: "xhigh").plan.isEmpty)
  }

  @Test func invalidCustomModelsAndUnknownEffortsAreNotChanges() {
    let gemini = session("gemini", .idle, Self.ready)
    #expect(evaluate(gemini, model: "provider:gemini-4-neon").plan.isEmpty)
    #expect(ModelSheetPolicy.hasInvalidModel("provider:gemini-4-neon", agent: "gemini"))
    #expect(evaluate(gemini, model: "google/gemini-4-neon").canSwitch)
    #expect(evaluate(session("claude", .idle, Self.ready), model: "bad;value").plan.isEmpty)
    #expect(evaluate(session("claude", .idle, Self.ready), effort: "turbo").plan.isEmpty)
  }

  /// "Current" marks the alias of the running model, so the list never shows a full id next to its own alias as two
  /// different choices.
  @Test func aliasOfTheRunningModelIsCurrent() {
    #expect(ModelSheetPolicy.isCurrent(model: "sonnet", current: "claude-sonnet-5-5"))
    #expect(!ModelSheetPolicy.isCurrent(model: "opus", current: "claude-sonnet-5-5"))
    #expect(!ModelSheetPolicy.isCurrent(model: "opus", current: nil))
  }

  // MARK: A busy agent

  /// Gemini's input line cannot be checked, so the host never advertises `.scheduleModelSwitch` for it.
  @Test func busyClaudeOnANewHostOffersSwitchWhenTheTurnEnds() {
    let agent = "claude"
    let caps: SessionCapabilities = [.readScreen, .sendText, .scheduleModelSwitch]
    let policy = evaluate(session(agent, .working, caps), model: "opus", effort: "xhigh")
    #expect(policy.primary == .afterTurn)
    #expect(policy.secondary == .none, "Only Codex offers an interrupt")
    #expect(policy.offersAfterTurn)
    #expect(policy.readOnlyMessage == nil)
    // With nothing picked the choice shows, but cannot be tapped.
    let empty = evaluate(session(agent, .working, caps))
    #expect(empty.offersAfterTurn && !empty.canSwitch)
  }

  @Test(arguments: ["claude", "gemini"])
  func busyAgentOnAnOlderHostOnlyWaits(_ agent: String) {
    let policy = evaluate(session(agent, .working, [.readScreen, .sendText]), effort: "low")
    #expect(!policy.canSwitch)
    #expect(!policy.offersAfterTurn)
    #expect(policy.readOnlyMessage?.contains("finishes its current turn") == true)
  }

  /// A newer hook says idle while the terminal still reports work: the host withholds `.switchModel` but can keep
  /// the switch, so the sheet offers that instead of a dead end.
  @Test func idleWithoutSwitchModelButWithScheduleOffersAfterTurn() {
    let policy = evaluate(
      session("claude", .needsYou(reason: .input), [.sendText, .scheduleModelSwitch]),
      model: "opus"
    )
    #expect(policy.primary == .afterTurn)
    #expect(policy.offersAfterTurn)
    #expect(policy.readOnlyMessage == nil)
  }

  @Test func codexWhileWorkingOffersAfterTurnAndAnExplicitInterrupt() {
    let newer = evaluate(session("codex", .working, [.sendText, .scheduleModelSwitch]), model: "gpt-6-sol")
    #expect(newer.primary == .afterTurn)
    #expect(newer.secondary == .interruptAndSwitch)
    let older = evaluate(session("codex", .working, [.sendText]), model: "gpt-6-sol")
    #expect(older.primary == .none)
    #expect(older.secondary == .interruptAndSwitch)
    #expect(!older.offersAfterTurn)
  }

  @Test func aWaitingOrPendingSwitchBlocksAnother() {
    var row = session("claude", .working, [.sendText, .scheduleModelSwitch])
    row.model = SessionModel(name: "claude-sonnet-5-5")
    row.model?.scheduled = ScheduledModelSwitch(
      plan: ModelSwitchPlan(model: "opus"), scheduledAt: .now, expiresAt: .now.addingTimeInterval(900),
      status: .waiting
    )
    #expect(!evaluate(row, effort: "low").canSwitch)
    row.model?.scheduled?.status = .dropped
    #expect(evaluate(row, effort: "low").primary == .afterTurn)
    row.model?.pendingChange = ModelChange(field: .model, value: "opus")
    #expect(!evaluate(row, effort: "low").canSwitch)
  }

  // MARK: Sending in order

  @Test func modelIsConfirmedBeforeEffortAndAFailureStopsTheRest() async {
    let client = FakeHostClient()
    let both = await ModelSwitchSequence.run(
      ModelSwitchPlan(model: "opus", effort: "xhigh"), interrupt: false, sessionId: "s", client: client
    )
    #expect(both == "Both changes confirmed by the agent.")
    #expect(client.calls == [
      .setModel(ModelChange(field: .model, value: "opus"), "s"), .setModel(
        ModelChange(field: .effort, value: "xhigh"),
        "s"
      ),
    ])

    let failing = FakeHostClient()
    failing.nextError = .server(WireError(code: .refused, message: "Refused."))
    let stopped = await ModelSwitchSequence.run(
      ModelSwitchPlan(model: "opus", effort: "xhigh"), interrupt: true, sessionId: "s", client: failing
    )
    #expect(failing.calls == [.setModel(ModelChange(field: .model, value: "opus", interrupt: true), "s")])
    #expect(stopped == "Refused. The effort change was not sent.")
  }

  // MARK: Helpers

  private func evaluate(
    _ session: SessionSummary, model: String? = nil, effort: String? = nil, custom: Bool = false
  ) -> ModelSheetPolicy {
    ModelSheetPolicy.evaluate(ModelSheetPolicy.Input(
      session: session, model: model, effort: effort, customModel: custom, isLive: true, hasClient: true,
      isSending: false
    ))
  }

  private func session(_ agent: String, _ state: SessionState, _ capabilities: SessionCapabilities) -> SessionSummary {
    SessionSummary(
      id: "zmx:\(agent)", title: "Session", agent: agent, source: "zmx", cwd: "/Users/example/dev/app",
      state: state, statusSource: .stateFile, updatedAt: Date(), capabilities: capabilities
    )
  }
}
