import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The session view's model: stop button (TAM-17), live card (TAM-16), keys sheet (TAM-33) and follow the
/// bottom (TAM-40). Every write happens only in a method a tap calls.
@Suite(.timeLimit(.minutes(5)))
struct SessionViewModelTests {
  static let workingScreen = [
    "⏺ Reading the router",
    "  ⎿  Read 120 lines",
    "✻ Cogitating… (12s · ↓ 300 tokens)",
    String(repeating: "─", count: 40),
    "❯ ",
    String(repeating: "─", count: 40),
  ].joined(separator: "\r\n")

  func make(
    state: SessionState = .working,
    capabilities: SessionCapabilities = [.sendText, .sendKeys, .readTranscript, .readScreen],
    screen: String? = workingScreen
  ) -> Harness {
    let store = HostStore()
    var session = SessionSummary(
      id: "s1", title: "Session", agent: "claude", source: "zmx", cwd: nil, state: state,
      statusSource: .hook, updatedAt: Date(), capabilities: capabilities
    )
    session.keyboardRevision = UUID()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    if let screen {
      store.apply(.screen(ScreenSnapshot(sessionId: "s1", columns: 80, rows: 24, vt: screen, capturedAt: Date())))
    }
    store.setConnection(.live, liveID: UUID())
    let client = FakeHostClient()
    return Harness(
      model: SessionDetailModel(sessionId: "s1", store: store, client: client),
      client: client,
      store: store
    )
  }

  struct Harness {
    let model: SessionDetailModel
    let client: FakeHostClient
    let store: HostStore
  }

  // MARK: Stop button (TAM-17)

  @Test func stopWithTextInterruptsAndSendsInOneWrite() async {
    let harness = make()
    let model = harness.model, client = harness.client
    model.draft = "Use pnpm instead"
    #expect(model.canInterrupt)
    await model.stop()
    #expect(client.calls == [.interrupt("Use pnpm instead", "s1")])
    #expect(model.draft.isEmpty)
  }

  @Test func stopWithoutTextOnlyPressesEscape() async {
    let harness = make()
    let model = harness.model, client = harness.client
    model.draft = "  \n"
    await model.stop()
    #expect(client.calls == [.key(.escape, "s1")])
    #expect(model.draft == "  \n")
  }

  @Test func noStopButtonUnlessTheAgentWorks() async {
    let harness = make(state: .idle)
    let model = harness.model, client = harness.client
    model.draft = "hello"
    #expect(!model.canInterrupt)
    await model.stop()
    #expect(client.calls.isEmpty)
  }

  @Test func failedInterruptKeepsTheTextInItsBubbleAndExplains() async {
    let harness = make()
    let model = harness.model, client = harness.client
    client.nextError = .notConnected
    model.draft = "important"
    await model.stop()
    #expect(model.outbox.first?.draft == "important")
    #expect(model.undecidedMessage?.receiptRefusal == ConnectionError.notConnected.message)
    #expect(model.draft.isEmpty && model.errorMessage == nil)
  }

  // MARK: Follow the bottom (TAM-40)

  @Test func sendingAndStoppingResumeFollowing() async {
    let harness = make()
    let model = harness.model
    model.follow.userScrolling(true)
    model.follow.scrolled(distanceFromBottom: 500)
    #expect(!model.follow.isFollowing)
    model.draft = "next"
    await model.send()
    #expect(model.follow.isFollowing)

    model.follow.scrolled(distanceFromBottom: 500)
    model.draft = "stop and do this"
    await model.stop()
    #expect(model.follow.isFollowing)
  }

  @Test func aNewModelFollowsFromTheStart() {
    #expect(make().model.follow.isFollowing)
  }

  // MARK: Live card (TAM-16)

  @Test func liveCardShowsTheScreenTailWhileWorkingInChat() {
    let harness = make()
    let model = harness.model, store = harness.store
    #expect(model.showsLiveCard)
    #expect(model.liveTail?.activity == "Cogitating… (12s · ↓ 300 tokens)")
    #expect(model.liveTail?.lines == ["⏺ Reading the router", "  ⎿  Read 120 lines"])

    model.mode = .terminal
    #expect(!model.showsLiveCard)
    model.mode = .chat

    store.apply(.sessionUpdated(seq: 2, session: SessionSummary(
      id: "s1", title: "Session", agent: "claude", source: "zmx", cwd: nil, state: .idle,
      statusSource: .hook, updatedAt: Date(), capabilities: [.sendText, .readScreen]
    )))
    #expect(!model.showsLiveCard)
  }

  @Test func noLiveCardWithoutAScreen() {
    #expect(make(screen: nil).model.liveTail == nil)
    #expect(!make(capabilities: [.sendText, .readTranscript]).model.showsLiveCard)
  }

  // MARK: Keys sheet (TAM-33)

  @Test func keysSheetKeysGoToTheSessionAndAreReported() async {
    let harness = make()
    let model = harness.model, client = harness.client
    await model.sendKey(.backspace)
    await model.sendKey(.seven)
    #expect(client.calls == [.key(.backspace, "s1"), .key(.seven, "s1")])
    #expect(model.lastSentKey == "Sent 7")
  }

  @Test func stickyCtrlSendsOneControlKeyThenReleases() async {
    let harness = make()
    let model = harness.model, client = harness.client
    await model.sendControl("r")
    #expect(client.calls.isEmpty, "a letter without Ctrl latched sends nothing")
    model.toggleCtrl()
    #expect(model.ctrlLatched)
    await model.sendControl("r")
    #expect(client.calls == [.key(.ctrlR, "s1")])
    #expect(!model.ctrlLatched)
    #expect(model.lastSentKey == "Sent ⌃R")
    model.toggleCtrl()
    model.toggleCtrl()
    #expect(!model.ctrlLatched)
  }

  @Test func pasteSendsTheClipboardWithoutEnter() async {
    let harness = make()
    let model = harness.model, client = harness.client
    await model.paste([])
    await model.paste(["~/notes.md"])
    #expect(client.calls == [.paste("~/notes.md", "s1")])
    #expect(model.lastSentKey == "Pasted 10 characters")
  }

  @Test func noKeysWithoutTheCapability() async {
    let harness = make(capabilities: [.sendText])
    let model = harness.model, client = harness.client
    await model.sendKey(.escape)
    model.toggleCtrl()
    await model.sendControl("c")
    #expect(client.calls.isEmpty)
  }
}
