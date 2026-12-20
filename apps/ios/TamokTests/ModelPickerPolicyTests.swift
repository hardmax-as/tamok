import Foundation
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ModelPickerPolicyTests {
  @Test(arguments: ["claude", "gemini"])
  func idleWritableSessionWithSwitchModelCapabilityCanSwitch(_ agent: String) {
    let target = agent == "claude" ? "sonnet" : "gemini-4-carbon"
    let current = agent == "claude" ? "claude-opus-5-5" : "gemini-4-neon"
    let session = makeSession(
      agent: agent,
      state: .idle,
      capabilities: [.readScreen, .readTranscript, .sendText, .sendKeys, .switchModel]
    )
    let policy = evaluate(session: session, field: .model, value: target, current: current)
    #expect(policy.canSwitch)
    #expect(!policy.requiresInterrupt)
    #expect(policy.readOnlyMessage == nil)

    let effortPolicy = evaluate(session: session, field: .effort, value: "low", current: "high")
    #expect(effortPolicy.canSwitch)
    #expect(!effortPolicy.requiresInterrupt)
  }

  @Test(arguments: ["claude", "gemini"])
  func waitingForInputWithSwitchModelCapabilityCanSwitch(_ agent: String) {
    let target = agent == "claude" ? "haiku" : "gemini-4-hydrogen"
    let session = makeSession(
      agent: agent,
      state: .needsYou(reason: .input),
      capabilities: [.sendText, .switchModel]
    )
    let policy = evaluate(session: session, field: .model, value: target, current: nil)
    #expect(policy.canSwitch)
    #expect(!policy.requiresInterrupt)
  }

  @Test(arguments: ["claude", "gemini"])
  func busyPermissionReadOnlyAndLegacyHostFallBackToReadOnly(_ agent: String) {
    let target = agent == "claude" ? "sonnet" : "gemini-4-carbon"

    let working = makeSession(agent: agent, state: .working, capabilities: [.sendText, .switchModel])
    let workingPolicy = evaluate(session: working, field: .model, value: target, current: nil)
    #expect(!workingPolicy.canSwitch)
    #expect(!workingPolicy.requiresInterrupt)
    #expect(workingPolicy.readOnlyMessage != nil)

    var withPermission = makeSession(
      agent: agent, state: .needsYou(reason: .permission), capabilities: [.sendText, .switchModel]
    )
    withPermission.pendingPermission = PermissionRequest(
      id: "p1", kind: .toolUse, tool: "Bash", summary: "Run tests", detail: "swift test", askedAt: Date()
    )
    let permPolicy = evaluate(session: withPermission, field: .model, value: target, current: nil)
    #expect(!permPolicy.canSwitch)
    #expect(permPolicy.readOnlyMessage?.contains("pending request") == true)

    let readOnly = makeSession(agent: agent, state: .idle, capabilities: [.readScreen, .readTranscript])
    let readOnlyPolicy = evaluate(session: readOnly, field: .model, value: target, current: nil)
    #expect(!readOnlyPolicy.canSwitch)
    #expect(readOnlyPolicy.readOnlyMessage?.contains("read-only") == true)

    // Older host that does not advertise .switchModel keeps Claude/Gemini read-only.
    let legacy = makeSession(agent: agent, state: .idle, capabilities: [.readScreen, .sendText])
    let legacyPolicy = evaluate(session: legacy, field: .model, value: target, current: nil)
    #expect(!legacyPolicy.canSwitch)
    #expect(legacyPolicy.readOnlyMessage != nil)
  }

  @Test func geminiRejectsColonsAndControlCharsWhileCodexKeepsInterruptSupport() {
    let gemini = makeSession(agent: "gemini", state: .idle, capabilities: [.sendText, .switchModel])
    let badColon = evaluate(session: gemini, field: .model, value: "provider:gemini-4-neon", current: nil)
    #expect(!badColon.canSwitch)
    let goodSlash = evaluate(session: gemini, field: .model, value: "google/gemini-4-neon", current: nil)
    #expect(goodSlash.canSwitch)

    let codexWorking = makeSession(agent: "codex", state: .working, capabilities: [.sendText])
    let codexPolicy = evaluate(session: codexWorking, field: .model, value: "gpt-6-sol", current: "gpt-6-astra")
    #expect(codexPolicy.canSwitch)
    #expect(codexPolicy.requiresInterrupt)
    #expect(codexPolicy.readOnlyMessage == nil)
  }

  private func evaluate(
    session: SessionSummary?,
    field: ModelChange.Field,
    value: String,
    current: String?
  ) -> ModelPickerPolicy {
    ModelPickerPolicy.evaluate(ModelPickerPolicy.Input(
      session: session, field: field, value: value, current: current,
      isLive: true, hasClient: true, isSending: false
    ))
  }

  private func makeSession(
    agent: String,
    state: SessionState,
    capabilities: SessionCapabilities
  ) -> SessionSummary {
    SessionSummary(
      id: "zmx:\(agent)",
      title: "Session",
      agent: agent,
      source: "zmx",
      cwd: "/Users/example/dev/app",
      state: state,
      statusSource: .stateFile,
      updatedAt: Date(),
      capabilities: capabilities
    )
  }
}
