import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Send now on a queued message (TAM-184): offered only for an agent with a send-now key while it works and something
/// waits, confirmed first, one write per tap, and the bubble becomes an ordinary message when the agent takes it.
@Suite(.timeLimit(.minutes(5)))
struct SendNowModelTests {
  static let terminal = UUID(uuidString: "5E5E5E5E-0000-4000-8000-0000000000D4") ?? UUID()

  func make(
    capabilities: SessionCapabilities = [.sendText, .sendKeys, .readTranscript, .sendQueuedNow],
    state: SessionState = .working,
    queued: Bool = true,
    live: Bool = true
  ) -> (SessionDetailModel, FakeHostClient) {
    let store = HostStore()
    var session = SessionSummary(
      id: "s1", title: "Session", agent: "claude", source: "zmx", cwd: nil, state: state, statusSource: .hook,
      updatedAt: Date(), capabilities: capabilities
    )
    session.terminalInstance = Self.terminal
    var entries = [TranscriptEntry(id: "u1", role: .user, text: "Write the notes", timestamp: Date())]
    if queued {
      entries.append(TranscriptEntry(
        id: "queue:1", role: .user, text: "Breaking changes first", timestamp: Date(), kind: .queued
      ))
    }
    session.queueReview = QueueReview(turn: UUID(), entries: entries)
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.apply(.transcript(sessionId: "s1", entries: entries, replace: true))
    store.setConnection(live ? .live : .reconnecting(since: Date(), attempt: 1))
    let client = FakeHostClient()
    return (SessionDetailModel(sessionId: "s1", store: store, client: client), client)
  }

  @Test func offeredOnlyForAnAgentWithSendNowWhileItWorksWithSomethingWaiting() {
    #expect(make().0.canSendQueuedNow)
    #expect(!make(capabilities: [.sendText, .sendKeys, .readTranscript]).0.canSendQueuedNow, "Codex: no send-now key")
    #expect(!make(state: .idle).0.canSendQueuedNow, "an idle agent takes its queue by itself")
    #expect(!make(queued: false).0.canSendQueuedNow)
    #expect(!make(live: false).0.canSendQueuedNow)
  }

  @Test func theTapAsksFirstAndOnlyTheConfirmationWrites() async {
    let (model, client) = make()
    model.requestSendNow()
    #expect(model.confirmingSendNow)
    #expect(model.sendNowMessage.contains("Breaking changes first"))
    #expect(client.calls.isEmpty, "the tap alone writes nothing")
    await model.sendQueuedNow()
    #expect(client.calls == [.sendNow("s1")])
    #expect(client.instances == [Self.terminal])
    #expect(!model.confirmingSendNow && !model.isSendingNow)
  }

  @Test func aSecondTapWhileTheFirstIsOnItsWayWritesNothing() async {
    let (model, client) = make()
    model.isSendingNow = true
    model.requestSendNow()
    #expect(!model.confirmingSendNow)
    await model.sendQueuedNow()
    #expect(client.calls.isEmpty)
  }

  @Test func aRefusalIsShownAndNothingElseIsSent() async {
    let (model, client) = make()
    model.requestSendNow()
    client.nextError = .server(WireError(code: .notSupported, message: "This agent has no Send now."))
    await model.sendQueuedNow()
    #expect(client.calls == [.sendNow("s1")])
    #expect(model.errorMessage != nil)
  }

  @Test func theBubbleBecomesAnOrdinaryMessageWhenTheAgentTakesIt() {
    let (model, _) = make()
    let store = model.store
    #expect(model.transcript.last?.kind == .queued)
    store.apply(.transcript(sessionId: "s1", entries: [
      TranscriptEntry(id: "u1", role: .user, text: "Write the notes", timestamp: Date()),
      TranscriptEntry(id: "u2", role: .user, text: "Breaking changes first", timestamp: Date()),
    ], replace: true))
    #expect(model.transcript.map(\.text) == ["Write the notes", "Breaking changes first"])
    #expect(model.transcript.allSatisfy { $0.kind == nil })
    #expect(!model.canSendQueuedNow)
  }

  @Test func replacementWithSameIDAndCountInvalidatesOpenConfirmation() async throws {
    let (model, client) = make()
    model.requestSendNow()
    let entry = TranscriptEntry(id: "queue:1", role: .user, text: "Different", kind: .queued)
    var session = try #require(model.session)
    session.queueReview = try QueueReview(turn: #require(session.queueReview).turn, entries: [entry])
    model.store.apply(.sessionUpdated(seq: 2, session: session))
    model.store.apply(.transcript(sessionId: "s1", entries: [entry], replace: true))
    #expect(model.sendNowMessage.contains("Breaking changes first"))
    await model.sendQueuedNow()
    #expect(client.calls.isEmpty && model.errorMessage != nil)
  }
}
