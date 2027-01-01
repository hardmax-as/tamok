import SwiftUI
@testable import Tamok
@testable import TamokClient
import TamokProtocol
import Testing

/// The one-page model and effort sheet.
@Suite(.timeLimit(.minutes(5)))
struct ModelSheetSnapshotTests {
  static let now = Date(timeIntervalSince1970: 1_796_558_400)

  /// Claude Code idle with its effort not reported yet; opus and xhigh picked: what is current, picked and changes.
  @Test(arguments: [
    (TamokSnapshot.Appearance.light, DynamicTypeSize.large), (.dark, .large), (.light, .accessibility3),
  ])
  func bothPicked(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    let sheet = ModelPickerSheet(
      sessionId: "claude", store: store(claude(.idle)), client: FakeHostClient(), model: "opus", effort: "xhigh"
    )
    .font(.hanken(.body)).tint(Palette.ink)
    let name = size == .large ? appearance.rawValue : TamokSnapshot.name(size)
    TamokSnapshot.assert(
      sheet, named: name, appearance: appearance, size: size, height: size == .large ? 1500 : 3600
    )
  }

  /// A working agent: the sheet says to wait for the end of the turn and sends nothing.
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func busyAgent(appearance: TamokSnapshot.Appearance) {
    let sheet = ModelPickerSheet(
      sessionId: "claude", store: store(claude(.working)), client: FakeHostClient(), model: "opus", effort: "xhigh"
    )
    .font(.hanken(.body)).tint(Palette.ink)
    TamokSnapshot.assert(sheet, named: appearance.rawValue, appearance: appearance, height: 1500)
  }

  private func store(_ session: SessionSummary) -> HostStore {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(.live)
    return store
  }

  private func claude(_ state: SessionState) -> SessionSummary {
    var session = SessionSummary(
      id: "claude", title: "Refactor auth middleware", agent: "claude", source: "keeper",
      cwd: "/Users/demo/dev/shop", state: state, statusSource: .stateFile, updatedAt: Self.now,
      capabilities: SessionCapabilities([.readScreen, .readTranscript, .sendText, .sendKeys])
        .union(state == .idle ? .switchModel : [])
    )
    session.model = SessionModel(name: "claude-sonnet-5-5", observedAt: Self.now)
    return session
  }
}
