import Foundation
@testable import Tamok
import TamokProtocol
import Testing

/// When the inbox row menu offers "Archive…". The phone has no way to end a terminal.
@Suite(.timeLimit(.minutes(5)))
struct ArchiveSessionSheetTests {
  private func session(_ state: SessionState, _ capabilities: SessionCapabilities) -> SessionSummary {
    SessionSummary(
      id: "s", title: "Finished", agent: "claude", source: "tmux", cwd: "/tmp/s", state: state,
      statusSource: .heuristic, updatedAt: Date(), capabilities: capabilities
    )
  }

  @Test func onlyAFinishedSessionOnAHostThatParksOffersArchive() {
    for state in [SessionState.idle, .done, .failed, .unknown] {
      #expect(ArchiveSessionSheet.offers(session(state, [.park])))
      #expect(!ArchiveSessionSheet.offers(session(state, [.readScreen, .sendText])), "an older host cannot park")
    }
    for state in [SessionState.working, .needsYou(reason: .permission), .needsYou(reason: .question)] {
      #expect(!ArchiveSessionSheet.offers(session(state, [.park])), "never while the agent works or asks")
    }
  }

  @Test func aParkedSessionOffersNoSecondArchive() {
    var parked = session(.done, [.park])
    parked.parking = SessionParking(since: Date(), until: nil)
    #expect(!ArchiveSessionSheet.offers(parked))
  }
}
