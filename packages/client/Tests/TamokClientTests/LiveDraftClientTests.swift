import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Live typing (TAM-133): the phone's tracker and the connection's live draft writes.
@Suite(.timeLimit(.minutes(5)))
struct LiveDraftTrackerTests {
  let terminal = UUID()

  @Test func editsCarryTheWholeDraftAndOneIsInFlightAtATime() throws {
    var tracker = LiveDraftTracker()
    let first = try tracker.edit("Ch", terminal)
    #expect(first.seq == 1 && first.text == "Ch" && first.instance == terminal)
    #expect(tracker.nextEdit(text: "Check", instance: terminal) == nil, "one edit in flight")
    tracker.confirm(first)
    let second = try tracker.edit("Check", terminal)
    #expect(second.seq == 2 && second.id == first.id && second.text == "Check")
    tracker.confirm(second)
    #expect(tracker.typed == "Check")
    #expect(tracker.isCaughtUp(with: "Check"))
    #expect(tracker.nextEdit(text: "Check", instance: terminal) == nil, "nothing to type")
  }

  /// A line break or an emoji is never typed live: the tracker is caught up once the typeable part is in.
  @Test func onlyTheTypeablePartIsSent() throws {
    var tracker = LiveDraftTracker()
    let edit = try tracker.edit("Hi\nthere", terminal)
    tracker.confirm(edit)
    #expect(tracker.typed == "Hi")
    #expect(tracker.nextEdit(text: "Hi\nthere 👋", instance: terminal) == nil)
    #expect(tracker.isCaughtUp(with: "Hi\nthere"))
    var empty = LiveDraftTracker()
    #expect(empty.nextEdit(text: "\nlater", instance: terminal) == nil)
  }

  @Test func aLargePasteTakesSeveralEdits() {
    var tracker = LiveDraftTracker()
    let text = String(repeating: "x", count: 450)
    var edits = 0
    while let edit = tracker.nextEdit(text: text, instance: terminal) {
      tracker.confirm(edit)
      edits += 1
    }
    #expect(edits == 3)
    #expect(tracker.typed == text)
  }

  @Test func aPromptPausesButTheNextEditTriesAgain() throws {
    var tracker = LiveDraftTracker()
    let edit = try tracker.edit("y", terminal)
    let waiting = WireError(code: .refused, message: "The agent is waiting.", noSessionInput: true)
    tracker.fail(edit, error: .server(waiting))
    #expect(tracker.pause == .waiting("The agent is waiting."))
    #expect(!tracker.mayHaveTyped)
    let retry = try tracker.edit("yes", terminal)
    #expect(retry.seq == 2)
    tracker.confirm(retry)
    #expect(tracker.pause == nil)
  }

  /// A lost answer may hide a typed edit. The tracker assumes it landed; the host's own record decides. The same goes
  /// for an edit on its way when the host unpairs the device: the host may type it and then close.
  @Test(arguments: [ConnectionError.timeout, .closed, .unauthorized])
  func aLostAnswerCountsAsMaybeTyped(error: ConnectionError) throws {
    var tracker = LiveDraftTracker()
    let edit = try tracker.edit("Hello", terminal)
    tracker.fail(edit, error: error)
    #expect(tracker.mayHaveTyped)
    #expect(tracker.pause == nil)
    let next = try tracker.edit("Hello you", terminal)
    #expect(next.seq == 2 && next.id == edit.id)
  }

  @Test(arguments: [ConnectionError.notConnected, .updateRequired])
  func neverSentEditsChangeNothing(error: ConnectionError) throws {
    var tracker = LiveDraftTracker()
    let edit = try tracker.edit("a", terminal)
    tracker.fail(edit, error: error)
    #expect(!tracker.mayHaveTyped && tracker.pause == nil && tracker.typed.isEmpty)
    #expect(tracker.nextEdit(text: "a", instance: terminal)?.seq == 2)
  }

  /// A replaced terminal before anything was typed starts a new draft there; after typing, live typing stops for
  /// the draft, since the old text might still be in the input line.
  @Test func aNewTerminalRestartsOrStopsTheDraft() throws {
    var fresh = LiveDraftTracker()
    let first = try fresh.edit("a", terminal)
    fresh.fail(first, error: .notConnected)
    let moved = try fresh.edit("a", UUID())
    #expect(moved.id != first.id && moved.seq == 1)

    var typed = LiveDraftTracker()
    let edit = try typed.edit("a", terminal)
    typed.confirm(edit)
    #expect(typed.nextEdit(text: "ab", instance: UUID()) == nil)
    #expect(typed.pause == .stopped(LiveDraftTracker.terminalChanged))
  }

  @Test func staleOrFailedWritesStopOnlyWhenSomethingWasTyped() throws {
    let stale = WireError(code: .stalePrompt, message: "Lost", noSessionInput: true)
    var untouched = LiveDraftTracker()
    let early = try untouched.edit("a", terminal)
    untouched.fail(early, error: .server(stale))
    #expect(untouched.pause == nil)
    let restarted = try untouched.edit("a", terminal)
    #expect(restarted.id != early.id && restarted.seq == 1)

    var typed = LiveDraftTracker()
    let confirmed = try typed.edit("a", terminal)
    typed.confirm(confirmed)
    let later = try typed.edit("ab", terminal)
    typed.fail(later, error: .server(stale))
    #expect(typed.isStopped)
    #expect(typed.nextEdit(text: "abc", instance: terminal) == nil)

    var failed = LiveDraftTracker()
    let edit = try failed.edit("a", terminal)
    failed.fail(edit, error: .server(WireError(code: .adapterFailed, message: "zmx")))
    #expect(failed.isStopped && failed.mayHaveTyped)
  }

  @Test func answersForAnOlderDraftAreIgnored() throws {
    var tracker = LiveDraftTracker()
    let edit = try tracker.edit("a", terminal)
    tracker.reset()
    tracker.confirm(edit)
    #expect(tracker.typed.isEmpty && !tracker.mayHaveTyped)
  }

  @Test func sendUsesTheNextSeqInTheDraftsTerminal() throws {
    var tracker = LiveDraftTracker()
    let confirmed = try tracker.edit("Go", terminal)
    tracker.confirm(confirmed)
    let submission = tracker.submission(text: "Go now", instance: UUID())
    #expect(submission.seq == 2 && submission.instance == terminal && submission.text == "Go now")
  }

  @Test func refusalsThatTypedNothingAreSafeToSendAgain() {
    let refusal = WireError(code: .stalePrompt, message: "Lost track", noSessionInput: true)
    #expect(!ConnectionError.server(refusal).mayHaveWrittenToSession)
    #expect(ConnectionError.server(WireError(code: .stalePrompt, message: "x")).mayHaveWrittenToSession)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct LiveDraftConnectionTests {
  @Test func editsAndSendGoOutOnceAndAreNeverQueuedWhileDisconnected() async throws {
    let draft = LiveDraft(id: UUID(), instance: UUID(), seq: 1, text: "Hi")
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .liveDraft(id, _, _), let .submitLiveDraft(id, _, _, _, _, _): [.writeResult(
            requestId: id,
            error: nil
          )]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnectionTests().makeConnection(factory, store: store)
    await #expect(throws: ConnectionError.notConnected) {
      try await connection.liveDraft(draft, sessionId: "s")
    }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    try await connection.liveDraft(draft, sessionId: "s")
    var final = draft
    final.seq = 2
    try await connection.submitLiveDraft(final, typed: true, interrupt: false, sessionId: "s")
    let transport = try #require(factory.all.first)
    let writes = await transport.sent.filter {
      switch $0 {
      case .liveDraft, .submitLiveDraft: true
      default: false
      }
    }
    #expect(writes.count == 2)
    if case let .submitLiveDraft(_, sessionId, sent, typed, interrupt, _) = writes.last {
      #expect(sessionId == "s" && sent == final && typed && !interrupt)
    } else {
      Issue.record("Send must be a submitLiveDraft frame")
    }
    #expect(factory.all.count == 1)
    await connection.stop()
  }
}

extension LiveDraftTracker {
  /// The next edit, which the test expects to exist.
  mutating func edit(_ text: String, _ instance: UUID) throws -> LiveDraft {
    let draft = nextEdit(text: text, instance: instance)
    return try #require(draft)
  }
}
