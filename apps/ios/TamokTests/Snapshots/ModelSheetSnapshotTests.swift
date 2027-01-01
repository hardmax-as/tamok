import SwiftUI
@testable import Tamok
@testable import TamokClient
import TamokProtocol
import Testing

/// The one-page model and effort sheet and the switch waiting in the model chip.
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

  /// A working agent on a host that keeps the switch: "Switch when this turn ends".
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func busyAgent(appearance: TamokSnapshot.Appearance) {
    let sheet = ModelPickerSheet(
      sessionId: "claude", store: store(claude(.working)), client: FakeHostClient(), model: "opus", effort: "xhigh"
    )
    .font(.hanken(.body)).tint(Palette.ink)
    TamokSnapshot.assert(sheet, named: appearance.rawValue, appearance: appearance, height: 1500)
  }

  /// The kept switch at the top of the sheet, with Cancel.
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func switchWaiting(appearance: TamokSnapshot.Appearance) {
    let sheet = ModelPickerSheet(
      sessionId: "claude",
      store: store(claude(.working, scheduled: .waiting)),
      client: FakeHostClient()
    )
    .font(.hanken(.body)).tint(Palette.ink)
    TamokSnapshot.assert(sheet, named: appearance.rawValue, appearance: appearance, height: 700)
  }

  /// The chip beside the composer: waiting ("opus · xhigh after this turn") and not applied.
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func pendingChip(appearance: TamokSnapshot.Appearance) {
    let host = HostStore()
    let chips = VStack(alignment: .leading, spacing: 12) {
      ModelPickerChip(session: claude(.working, scheduled: .waiting)) {}
      ModelPickerChip(session: claude(.working, scheduled: .waiting), compact: true) {}
      ModelPickerChip(session: claude(.idle, scheduled: .dropped)) {}
    }
    .environment(host)
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Palette.page)
    TamokSnapshot.assert(chips, named: appearance.rawValue, appearance: appearance, height: 200)
  }

  private func store(_ session: SessionSummary) -> HostStore {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(.live)
    return store
  }

  private func claude(_ state: SessionState, scheduled: ScheduledModelSwitch.Status? = nil) -> SessionSummary {
    var session = SessionSummary(
      id: "claude", title: "Refactor auth middleware", agent: "claude", source: "keeper",
      cwd: "/Users/demo/dev/shop", state: state, statusSource: .stateFile, updatedAt: Self.now,
      capabilities: SessionCapabilities([.readScreen, .readTranscript, .sendText, .sendKeys, .scheduleModelSwitch])
        .union(state == .idle ? .switchModel : [])
    )
    var model = SessionModel(name: "claude-sonnet-5-5", observedAt: Self.now)
    model.scheduled = scheduled.map {
      ScheduledModelSwitch(
        plan: ModelSwitchPlan(model: "opus", effort: "xhigh"), scheduledAt: Self.now,
        expiresAt: Self.now.addingTimeInterval(ScheduledModelSwitch.lifetime), status: $0,
        message: $0 == .dropped ? "The turn did not end within 15 minutes, so nothing was typed." : nil
      )
    }
    session.model = model
    return session
  }
}
