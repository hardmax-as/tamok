import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Live typing in the composer (TAM-133): which edits go out, when, and what Send does.
@Suite(.timeLimit(.minutes(5)))
struct LiveTypingModelTests {
  static let terminal = UUID(uuidString: "5E5E5E5E-0000-4000-8000-000000000001") ?? UUID()

  func make(
    state: SessionState = .idle,
    capabilities: SessionCapabilities = [.sendText, .sendKeys, .readScreen, .liveDraft],
    permission: PermissionRequest? = nil,
    live: Bool = true,
    draftStore: ComposerDraftStore? = nil
  ) -> (SessionDetailModel, FakeHostClient) {
    var session = SessionSummary(
      id: "s1", title: "Session", agent: "claude", source: "zmx", cwd: nil, state: state, statusSource: .hook,
      updatedAt: Date(), capabilities: capabilities, pendingPermission: permission
    )
    session.terminalInstance = Self.terminal
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(live ? .live : .reconnecting(since: Date(), attempt: 1))
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: "s1", store: store, client: client, draftStore: draftStore)
    model.livePacing = .zero
    model.composerFocused = true
    return (model, client)
  }

  func edits(_ client: FakeHostClient) -> [LiveDraft] {
    client.calls.compactMap { call -> LiveDraft? in
      if case let .live(draft, _) = call {
        draft
      } else {
        nil
      }
    }
  }

  @Test func eachUserEditGoesOutWithTheWholeDraftAndNoEnter() async {
    let (model, client) = make()
    #expect(model.liveTypingStatus == .live)
    model.editDraft("Fix")
    await model.settleLiveTyping()
    model.editDraft("Fix the tset")
    await model.settleLiveTyping()
    model.editDraft("Fix the test")
    await model.settleLiveTyping()
    let sent = edits(client)
    #expect(sent.map(\.text) == ["Fix", "Fix the tset", "Fix the test"])
    #expect(sent.map(\.seq) == [1, 2, 3])
    #expect(Set(sent.map(\.id)).count == 1 && sent.allSatisfy { $0.instance == Self.terminal })
    #expect(model.liveDraft.typed == "Fix the test")
    #expect(!client.calls.contains {
      if case .text = $0 {
        true
      } else {
        false
      }
    }, "typing never sends")
  }

  @Test func sendSubmitsTheLiveDraftOnceAndStartsANewOne() async {
    let (model, client) = make()
    model.editDraft("Ship it")
    await model.settleLiveTyping()
    let draftID = model.liveDraft.id
    await model.send()
    guard case let .submitLive(submitted, typed, interrupt, session)? = client.calls.last else {
      Issue.record("Send must submit the live draft")
      return
    }
    #expect(submitted.text == "Ship it" && submitted.id == draftID && submitted.seq == 2)
    #expect(typed && !interrupt && session == "s1")
    #expect(model.draft.isEmpty)
    #expect(model.liveDraft.id != draftID && model.liveDraft.instance == nil)
    #expect(model.transcript.map(\.text) == ["Ship it"])
  }

  /// Return on the phone keyboard adds a line break to the draft. It is never typed; Send carries it.
  @Test func aLineBreakIsNotTypedAndTheStatusSaysSendAddsIt() async {
    let (model, client) = make()
    model.editDraft("First")
    await model.settleLiveTyping()
    model.editDraft("First\n")
    await model.settleLiveTyping()
    model.editDraft("First\nSecond")
    await model.settleLiveTyping()
    #expect(edits(client).map(\.text) == ["First"])
    #expect(model.liveTypingStatus == .partial)
    await model.send()
    guard case let .submitLive(submitted, _, _, _)? = client.calls.last else {
      Issue.record("Send must submit the live draft")
      return
    }
    #expect(submitted.text == "First\nSecond")
  }

  @Test func nothingGoesOutWithoutFocusInTheBackgroundOfflineOrWhenTurnedOff() async {
    let (unfocused, unfocusedClient) = make()
    unfocused.composerFocused = false
    unfocused.editDraft("a")
    await unfocused.settleLiveTyping()
    #expect(unfocusedClient.calls.isEmpty)

    let (background, backgroundClient) = make()
    background.appIsActive = false
    background.editDraft("a")
    await background.settleLiveTyping()
    #expect(backgroundClient.calls.isEmpty)

    let (offline, offlineClient) = make(live: false)
    offline.editDraft("a")
    await offline.settleLiveTyping()
    #expect(offlineClient.calls.isEmpty)
    #expect(offline.liveTypingStatus == .waiting("Live typing resumes when the Mac is connected."))

    let (off, offClient) = make()
    off.liveTypingEnabled = false
    off.editDraft("a")
    await off.settleLiveTyping()
    #expect(off.liveTypingStatus == .off)
    await off.send()
    #expect(offClient.calls == [.text("a", "s1")], "without live typing Send works as before")
  }

  @Test func sessionsWithoutTheCapabilityKeepTodaysBehaviour() async {
    let (model, client) = make(capabilities: [.sendText, .sendKeys])
    model.editDraft("hello")
    await model.settleLiveTyping()
    #expect(model.liveTypingStatus == .off)
    await model.send()
    #expect(client.calls == [.text("hello", "s1")])
  }

  @Test func aPromptOrAQuestionPausesLiveTyping() async {
    let permission = PermissionRequest(
      id: "p1", kind: .toolUse, tool: "Bash", summary: "Run", detail: "npm test", askedAt: Date()
    )
    let (prompted, promptedClient) = make(state: .needsYou(reason: .permission), permission: permission)
    prompted.editDraft("yes")
    await prompted.settleLiveTyping()
    #expect(promptedClient.calls.isEmpty, "nothing is typed into a prompt")
    guard case .waiting = prompted.liveTypingStatus else {
      Issue.record("the indicator says live typing waits")
      return
    }
    let (asked, askedClient) = make(state: .needsYou(reason: .question))
    asked.editDraft("2")
    await asked.settleLiveTyping()
    #expect(askedClient.calls.isEmpty)
  }

  /// Programmatic changes (Send clearing the field, a failed Send restoring it) are not user edits.
  @Test func onlyTheUsersEditsAreMirrored() async {
    let (model, client) = make()
    model.draft = "From a template"
    await model.settleLiveTyping()
    #expect(edits(client).isEmpty, "a programmatic draft is not typed until the user edits it")
    model.editDraft("From a template!")
    await model.settleLiveTyping()
    #expect(edits(client).map(\.text) == ["From a template!"])
  }

  @Test func aHostWaitingOnAPromptPausesAndTheNextEditTriesAgain() async {
    let (model, client) = make()
    let waiting = WireError(code: .refused, message: "The agent is waiting for an answer.", noSessionInput: true)
    client.liveErrors = [.server(waiting)]
    model.editDraft("y")
    await model.settleLiveTyping()
    #expect(model.liveTypingStatus == .waiting("The agent is waiting for an answer."))
    model.editDraft("yes")
    await model.settleLiveTyping()
    #expect(edits(client).map(\.text) == ["y", "yes"])
    #expect(model.liveTypingStatus == .live)
  }

  /// The host lost track of what it typed: Send is refused without input, live typing stops for the draft, and Retry
  /// delivers it as one message.
  @Test func aLostDraftIsRefusedOnceThenSentAsOneMessage() async throws {
    let (model, client) = make()
    model.editDraft("Deploy")
    await model.settleLiveTyping()
    let lost = WireError(code: .stalePrompt, message: "Tamok lost track.", noSessionInput: true)
    client.nextError = .server(lost)
    await model.send()
    let item = try #require(model.outbox.first)
    #expect(item.canRetry && item.draft == "Deploy")
    #expect(model.undecidedMessage?
      .receiptRefusal == "The session changed before this was sent. Check it, then tap Retry.")
    #expect(model.liveTypingStatus == .stopped("Tamok lost track."))
    await model.retry(item.id)
    #expect(client.calls.last == .text("Deploy", "s1"))
    #expect(model.liveTypingStatus == .live, "the next draft is mirrored again")
  }

  /// The refused text is still in the terminal's input line. Whatever goes out next replaces it there; pasting after it
  /// would give the agent both.
  @Test func retryAndANewMessageReplaceTheTextLeftInTheTerminal() async throws {
    let refusal = ConnectionError.server(WireError(code: .refused, message: "Busy", noSessionInput: true))
    for startsOver in [false, true] {
      let (model, client) = make()
      model.editDraft("First")
      await model.settleLiveTyping()
      client.nextError = refusal
      await model.send()
      let item = try #require(model.outbox.first)
      #expect(item.canRetry && model.draft.isEmpty)
      if startsOver {
        model.dismissOutgoing(item.id)
        model.draft = "Second"
        await model.send()
      } else {
        await model.retry(item.id)
      }
      guard case let .submitLive(submitted, typed, _, _)? = client.calls.last else {
        Issue.record("The host must replace the input line")
        return
      }
      #expect(submitted.text == (startsOver ? "Second" : "First") && typed)
      #expect(model.liveDraft.instance == nil)
    }
  }

  @Test func stopAndSendSubmitsWithInterrupt() async {
    let (model, client) = make(state: .working)
    model.editDraft("Use pnpm")
    await model.settleLiveTyping()
    await model.stop()
    guard case let .submitLive(submitted, typed, interrupt, _)? = client.calls.last else {
      Issue.record("Stop must submit the live draft with interrupt")
      return
    }
    #expect(submitted.text == "Use pnpm" && typed && interrupt)
  }

  @Test func theIndicatorHasVoiceOverLabels() {
    #expect(LiveTypingIndicator.accessibilityLabel(.live).hasPrefix("Live typing on."))
    #expect(LiveTypingIndicator.accessibilityLabel(.partial).contains("Send adds line breaks"))
    #expect(LiveTypingIndicator.accessibilityLabel(.waiting("Reason.")) == "Live typing paused. Reason.")
  }

  @Test func closingTheSessionStopsLiveTyping() async {
    let (model, client) = make()
    model.closeComposer()
    model.editDraft("late")
    await model.settleLiveTyping()
    #expect(edits(client).isEmpty, "nothing is typed after the composer closes")
  }
}
