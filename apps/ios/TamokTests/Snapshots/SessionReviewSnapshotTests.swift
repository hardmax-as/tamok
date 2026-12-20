import SwiftUI
@testable import Tamok
@testable import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionReviewSnapshotTests {
  static let now = Date(timeIntervalSince1970: 1_796_558_400)

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func approvalAndQuestion(appearance: TamokSnapshot.Appearance) throws {
    let script = DemoScript(now: Self.now)
    for id in ["demo-auth", "demo-cache"] {
      let session = try #require(script.sessions.first { $0.id == id })
      let permission = try #require(session.pendingPermission)
      let card = ApprovalCard(
        permission: permission, agent: session.agent, canAnswer: true, isAnswering: false,
        allow: {}, deny: {}, choose: { _ in }
      )
      .padding(12).background(Palette.page)
      TamokSnapshot.assert(card, named: "\(id)-\(appearance.rawValue)", appearance: appearance, height: 400)
    }
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func modelPicker(appearance: TamokSnapshot.Appearance) {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: DemoScript(now: Self.now).sessions))
    store.setConnection(.live)
    let picker = ModelPickerSheet(sessionId: "demo-ci", store: store, client: FakeHostClient())
      .font(.hanken(.body)).tint(Palette.ink)
    TamokSnapshot.assert(picker, named: appearance.rawValue, appearance: appearance, height: 780)
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func pullRequest(appearance: TamokSnapshot.Appearance) {
    let sheet = PullRequestSheet(badge: DemoScript.ciBadge(131, state: .open, checks: .failing))
      .font(.hanken(.body)).tint(Palette.ink)
    TamokSnapshot.assert(sheet, named: appearance.rawValue, appearance: appearance, height: 780)
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func workingSession(appearance: TamokSnapshot.Appearance) throws {
    let suite = "live-card-snapshot-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: InboxStorageKey.liveCardExpanded)
    let card = LiveCardView(
      tail: LiveScreenTail(vt: "Editing Sources/Config/Parser.swift"), identity: AgentIdentity(program: "codex")
    )
    .defaultAppStorage(defaults)
    .padding(12).background(Palette.page)
    TamokSnapshot.assert(card, named: appearance.rawValue, appearance: appearance, height: 160)
  }
}
