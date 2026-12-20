import Foundation
import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing
import UIKit

@Suite(.timeLimit(.minutes(5)))
struct ChatSyncStatusTests {
  private func makeSession(id: String = "s1") -> SessionSummary {
    SessionSummary(
      id: id,
      title: "Chat sync test",
      agent: "claude",
      source: "rosta",
      cwd: nil,
      state: .idle,
      statusSource: .hook,
      updatedAt: Date(),
      capabilities: [.readTranscript, .sendText]
    )
  }

  @Test func statusResolutionCoversAllConnectionAndTranscriptStates() {
    let now = Date()
    #expect(ChatSyncStatus.resolve(
      connection: .offline(since: now, reason: "timeout"),
      transcriptState: .loaded, isSyncing: false, showingUpToDate: true, hasCached: true
    ) == .offline(hasCached: true))
    #expect(ChatSyncStatus.resolve(
      connection: .offline(since: now, reason: "timeout"),
      transcriptState: .loading, isSyncing: true, showingUpToDate: false, hasCached: false
    ) == .offline(hasCached: false))
    #expect(ChatSyncStatus.resolve(
      connection: .reconnecting(since: now, attempt: 1),
      transcriptState: .loaded, isSyncing: false, showingUpToDate: false, hasCached: true
    ) == .reconnecting(hasCached: true))
    #expect(ChatSyncStatus.resolve(
      connection: .unauthorized,
      transcriptState: .loaded, isSyncing: false, showingUpToDate: false, hasCached: true
    ) == .unauthorized(hasCached: true))
    #expect(ChatSyncStatus.resolve(
      connection: .connecting,
      transcriptState: .loaded, isSyncing: false, showingUpToDate: false, hasCached: true
    ) == .syncing)
    #expect(ChatSyncStatus.resolve(
      connection: .live,
      transcriptState: .loading, isSyncing: true, showingUpToDate: false, hasCached: false
    ) == .syncing)
    #expect(ChatSyncStatus.resolve(
      connection: .live,
      transcriptState: .loaded, isSyncing: true, showingUpToDate: false, hasCached: true
    ) == .syncing)
    #expect(ChatSyncStatus.resolve(
      connection: .live,
      transcriptState: .loaded, isSyncing: false, showingUpToDate: true, hasCached: true
    ) == .upToDate)
    #expect(ChatSyncStatus.resolve(
      connection: .live,
      transcriptState: .loaded, isSyncing: false, showingUpToDate: false, hasCached: true
    ) == .live)
    #expect(ChatSyncStatus.resolve(
      connection: .live,
      transcriptState: .unavailable(message: "Read error"), isSyncing: false, showingUpToDate: false, hasCached: false
    ) == .hidden)
    #expect(ChatSyncStatus.resolve(
      connection: .live,
      transcriptState: .partial, isSyncing: false, showingUpToDate: false, hasCached: true
    ) == .hidden)
  }

  @Test func syncConfirmationShowsUpToDateBrieflyThenSettlesToLive() async {
    let store = HostStore()
    store.setConnection(.live, liveID: UUID())
    store.apply(.snapshot(seq: 1, sessions: [makeSession()]))
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: "s1", store: store, client: client)
    model.upToDateHold = .milliseconds(80)
    model.manualSyncFloor = .milliseconds(30)

    await model.appear()
    #expect(model.chatSyncStatus == .syncing)
    #expect(client.calls == [.subscribe("s1")])

    store.apply(.transcript(
      sessionId: "s1",
      entries: [TranscriptEntry(id: "1", role: .assistant, text: "Hello")],
      replace: true
    ))
    model.noteTranscriptSynced()
    #expect(model.chatSyncStatus == .upToDate)

    try? await Task.sleep(for: .milliseconds(160))
    #expect(model.chatSyncStatus == .live)
  }

  @Test func manualRefreshHoldsSyncSpinnerBrieflyThenConfirmsUpToDate() async {
    let store = HostStore()
    store.setConnection(.live, liveID: UUID())
    store.apply(.snapshot(seq: 1, sessions: [makeSession()]))
    store.apply(.transcript(
      sessionId: "s1",
      entries: [TranscriptEntry(id: "1", role: .assistant, text: "Cached")],
      replace: true
    ))
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: "s1", store: store, client: client)
    model.upToDateHold = .milliseconds(100)
    model.manualSyncFloor = .milliseconds(70)
    #expect(model.chatSyncStatus == .live)

    await model.refreshTranscript()
    #expect(client.calls == [.subscribe("s1")])
    #expect(model.chatSyncStatus == .syncing)

    // Fast host answer arrives during manualSyncFloor: holds syncing until floor ends, then shows Up to date.
    store.apply(.transcript(
      sessionId: "s1",
      entries: [TranscriptEntry(id: "1", role: .assistant, text: "Cached")],
      replace: true
    ))
    model.noteTranscriptSynced()
    #expect(model.chatSyncStatus == .syncing)

    try? await Task.sleep(for: .milliseconds(110))
    #expect(model.chatSyncStatus == .upToDate)

    try? await Task.sleep(for: .milliseconds(160))
    #expect(model.chatSyncStatus == .live)
  }

  @Test func refreshWhenOfflineReconnectsWithoutWritingToSession() async {
    let store = HostStore()
    store.setConnection(.offline(since: Date(), reason: "No route"))
    store.apply(.snapshot(seq: 1, sessions: [makeSession()]))
    store.apply(.transcript(
      sessionId: "s1",
      entries: [TranscriptEntry(id: "1", role: .assistant, text: "Cached")],
      replace: true
    ))
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: "s1", store: store, client: client)
    #expect(model.chatSyncStatus == .offline(hasCached: true))

    await model.refreshTranscript()
    #expect(client.calls == [.reconnect])
  }

  @Test func droppedConnectionSurfacesBannerAndReconnectsOnTerminalAndChanges() async {
    let store = HostStore()
    store.setConnection(.reconnecting(since: Date(), attempt: 1))
    store.apply(.snapshot(seq: 1, sessions: [SessionSummary(
      id: "s1", title: "Terminal test", agent: "gemini", source: "zmx", cwd: nil,
      state: .working, statusSource: .heuristic, updatedAt: Date(),
      capabilities: [.readScreen, .readTerminalHistory, .readTranscript, .sendText, .sendKeys]
    )]))
    store.apply(.screen(ScreenSnapshot(
      sessionId: "s1", columns: 145, rows: 47, vt: "cached terminal", capturedAt: Date()
    )))
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: "s1", store: store, client: client)

    model.mode = .terminal
    #expect(!model.showsChatSync)
    #expect(model.showsConnectionBanner)
    #expect(model.connectionBannerStatus == .reconnecting(hasCached: true))

    await model.retryConnection()
    #expect(client.calls == [.reconnect])

    model.mode = .changes
    store.setConnection(.offline(since: Date(), reason: "No route"))
    #expect(!model.showsChatSync)
    #expect(model.showsConnectionBanner)
    #expect(model.connectionBannerStatus == .offline(hasCached: false))

    store.setConnection(.live, liveID: UUID())
    #expect(!model.showsConnectionBanner)
    model.mode = .terminal
    #expect(!model.showsConnectionBanner)
  }

  @Test func disappearCancelsSyncTimersAndClearsUpToDate() async {
    let store = HostStore()
    store.setConnection(.live, liveID: UUID())
    store.apply(.snapshot(seq: 1, sessions: [makeSession()]))
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: "s1", store: store, client: client)
    model.upToDateHold = .seconds(30)

    await model.appear()
    store.apply(.transcript(
      sessionId: "s1",
      entries: [TranscriptEntry(id: "1", role: .assistant, text: "Done")],
      replace: true
    ))
    model.noteTranscriptSynced()
    #expect(model.chatSyncStatus == .upToDate)

    await model.disappear()
    #expect(!model.showingUpToDate)
    #expect(!model.manualSyncHold)
  }

  @Test func compactPillFitsBesideModeSwitchWithAccessibleTapTarget() {
    for status in [ChatSyncStatus.syncing, .upToDate, .live] {
      let view = ChatSyncPill(status: status) {}
        .environment(\.dynamicTypeSize, .large)
        .fixedSize()
      let size = UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 200, height: 100))
      #expect(size.width <= 105, "status \(status) fits cleanly beside the centered mode switch on 375 pt iPhones")
      #expect(size.height >= 44, "status \(status) preserves a 44 pt tap target")
    }
  }
}
