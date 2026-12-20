import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ObservedTerminalScreensTests {
  private func frame(_ text: String, session: String = "fixture") -> ScreenSnapshot {
    ScreenSnapshot(sessionId: session, columns: 72, rows: 16, vt: text, capturedAt: Date())
  }

  @Test func earlierObservedGridSurvivesRedrawsAndSourceHistoryWins() throws {
    let first = frame("first grid")
    let second = frame("second grid")
    let live = frame("current grid")
    var observed = ObservedTerminalScreens()
    for screen in [first, frame(first.vt + "\u{1B}]0;hidden\u{7}"), second, live] {
      observed.record(
        screen,
        instance: nil
      )
    }
    #expect(observed.screens == [first, second, live])

    var reading = TerminalHistoryReading.live
    reading.begin(at: live, observations: observed)
    let request = try #require(reading.request)
    observed.record(frame("redraw"), instance: nil)
    reading.receive(nil, for: request)
    #expect(reading.frozen == second && reading.page == nil)
    #expect(reading.offersChat(capabilities: [.readTranscript]))
    reading.moveObserved(by: -1)
    #expect(reading.frozen == first)
    reading.moveObserved(by: 1)
    #expect(reading.frozen == second)

    reading = .live
    reading.begin(at: live, observations: observed)
    let retained = TerminalHistory(text: "source rows", columns: 72)
    try reading.receive(retained, for: #require(reading.request))
    #expect(reading.page == retained)
  }

  @Test(arguments: [false, true]) func observedGridsAlsoWorkWithoutASourcePage(readSource: Bool) throws {
    let first = frame("earlier")
    let live = frame("now")
    var observed = ObservedTerminalScreens()
    observed.record(first, instance: nil)
    observed.record(live, instance: nil)
    var reading = TerminalHistoryReading.live
    reading.begin(at: live, observations: observed, readSource: readSource)
    if readSource {
      let id = try #require(reading.request)
      reading.fail(.timeout, for: id)
    }
    #expect(reading.request == nil && reading.frozen == first)
  }

  @Test func observationIsBoundedAndClearsAcrossTerminals() {
    var observed = ObservedTerminalScreens()
    let instance = UUID()
    for i in 0 ... 40 {
      observed.record(frame(String(i)), instance: instance)
    }
    #expect(observed.screens.count == ObservedTerminalScreens.maxScreens)
    for i in 1 ... 8 {
      observed.record(frame(String(repeating: "字", count: 50000) + String(i)), instance: instance)
    }
    #expect(observed.screens.reduce(0) { $0 + $1.vt.utf8.count } <= ObservedTerminalScreens.maxBytes)
    let other = frame("other", session: "other")
    observed.record(other, instance: instance)
    #expect(observed.screens == [other])
    let replacement = frame("replacement", session: "other")
    observed.record(replacement, instance: UUID())
    #expect(observed.screens == [replacement])
    var reading = TerminalHistoryReading.live
    reading.begin(at: replacement, observations: observed, readSource: false)
    #expect(reading.request == nil && reading.frozen == nil)
  }

  @Test(arguments: [false, true]) func replacementDiscardsTheLastLiveGrid(fullSnapshot: Bool) {
    let store = HostStore()
    var session = Fixtures.session("fixture", .idle)
    session.terminalInstance = UUID()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.apply(.screen(frame("old occupant")))
    session.terminalInstance = UUID()
    store.apply(fullSnapshot ? .snapshot(seq: 2, sessions: [session]) : .sessionUpdated(seq: 2, session: session))
    #expect(store.screens[session.id] == nil)
  }
}
