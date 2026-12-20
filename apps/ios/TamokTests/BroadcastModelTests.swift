import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct BroadcastModelTests {
  @Test func reviewFreezesHostQualifiedRowsAndConsumesOneConfirmation() async {
    let a = row("a", .failed)
    let b = row("b", .idle)
    let c = row("c", .needsYou(reason: .input))
    let draft = BroadcastModel()
    draft.message = " Status?\n  "
    draft.selectVisible([a, b, c])
    draft.review([a, b, c])
    draft.message = "edited"
    var calls: [String] = []
    await draft.confirm { recipient, text in
      #expect(text == " Status?\n  ")
      calls.append(recipient.id)
      switch recipient.id {
      case a.id: return .sent
      case b.id: return .skipped("State changed")
      default: return .failed("Receipt lost")
      }
    }
    await draft.confirm { _, _ in Issue.record("A second tap replayed a broadcast"); return .sent }
    #expect(calls == ["a/session", "b/session", "c/session"])
    #expect(draft.outcomes == [a.id: .sent, b.id: .skipped("State changed"), c.id: .failed("Receipt lost")])
  }

  @Test func canceledReviewAndChangedSelectionCannotSend() async {
    let row = row("a", .idle)
    let draft = BroadcastModel()
    draft.toggle(row)
    draft.message = "Continue"
    draft.review([row])
    draft.edit()
    await draft.confirm { _, _ in Issue.record("Canceled review sent"); return .sent }
    draft.review([self.row("a", .idle)])
    guard case .selecting = draft.phase else { Issue.record("The selection followed a replacement"); return }
    #expect(draft.outcomes.isEmpty)
  }

  @Test func leavingForegroundSkipsEveryUnsentRecipient() async {
    let rows = [row("a", .idle), row("b", .idle)]
    let draft = BroadcastModel()
    draft.message = "Continue"
    draft.selectVisible(rows)
    draft.review(rows)
    await draft.confirm { recipient, _ in
      #expect(recipient == rows[0])
      draft.leaveForeground()
      return .sent
    }
    #expect(draft.outcomes[rows[1].id] == .skipped("The app left the foreground."))
  }

  @Test func candidatesKeepIdenticalMachineNamesAndSessionIDsDistinct() {
    var session = SessionSummary(
      id: "same",
      title: "Task",
      agent: "codex",
      source: "fixture",
      cwd: "/repo",
      state: .idle,
      statusSource: .stateFile,
      updatedAt: Date(),
      capabilities: [.sendText]
    )
    session.broadcastRevision = UUID()
    let hosts = ["a", "b", "offline"].map { id in
      HostInboxSource(host: InboxHost(id: id, name: "Machine"), sessions: [session], catalog: nil)
    }
    let candidates = BroadcastRecipient.candidates(in: InboxMerge.merge(hosts), live: ["a": UUID(), "b": UUID()])
    #expect(candidates.map(\.id) == ["a/same", "b/same"])
    #expect(candidates.map(\.host) == ["Machine (a)", "Machine (b)"])
  }

  @Test func filtersIntersectAndSelectionCanSpanFilters() {
    let rows = [row("a", .idle), row("b", .needsYou(reason: .input)), row("c", .failed)]
    let draft = BroadcastModel()
    for (filter, index) in [(BroadcastModel.Filter.failed, 2), (.idle, 0), (.input, 1)] {
      draft.filter = filter
      draft.folder = rows[index].repo
      draft.host = rows[index].key.hostId
      #expect(draft.visible(rows) == [rows[index]])
      draft.selectVisible(rows)
    }
    draft.folder = "/unrelated"
    #expect(draft.visible(rows).isEmpty)
    #expect(draft.selected(rows) == rows)
  }

  private func row(_ host: String, _ state: SessionState) -> BroadcastRecipient {
    BroadcastRecipient(
      key: HostSessionKey(hostId: host, sessionId: "session"),
      liveID: UUID(),
      revision: UUID(),
      host: host,
      title: "Example",
      folder: "/repo/work",
      repo: "/repo",
      state: state
    )
  }
}
