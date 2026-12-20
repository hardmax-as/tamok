import SwiftUI
@testable import Tamok
@testable import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct InboxModeSnapshotTests {
  @Test(arguments: InboxMode.allCases, TamokSnapshot.Appearance.allCases)
  func pairedMachines(mode: InboxMode, appearance: TamokSnapshot.Appearance) throws {
    let now = Date(timeIntervalSince1970: 1_796_558_400)
    let hosts = DemoProfile.allCases.map { profile in
      let script = profile == .laptop ? DemoScript(now: now) : DemoScript.macMini(now: now)
      let store = HostStore()
      store.apply(.snapshot(seq: 1, sessions: script.sessions))
      store.apply(.repos(DemoScript.repoCatalog(profile, at: now)))
      store.setConnection(.live)
      let connection = HostConnection(
        store: store, deviceId: "fixture", makeTransport: DemoHost(now: now, profile: profile).transportFactory()
      )
      return HostLink(id: profile.hostId, record: nil, demoProfile: profile, store: store, connection: connection)
    }
    let inbox = InboxMerge.merge(hosts.map(\.inboxSource))
    let groups = InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog, preferences: InboxPreferences(mode: mode),
      now: now, hosts: inbox.hosts
    )
    let group = try #require(groups.first { !$0.sessions.isEmpty })
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: InMemoryHostRecordStore(), pushKeys: nil
    )
    model.setHosts(hosts)
    let scene = ScrollView {
      LazyVStack(alignment: .leading, spacing: 8) {
        ConnectionPills(hosts: hosts, isDemo: true, showsDetails: .constant(false))
        InboxGroupView(
          group: group, collapsed: false, now: now, merged: inbox, pinned: [],
          openStart: { _ in }, toggleCollapsed: {}, toggleFavourite: { _ in }, togglePin: { _ in }
        )
      }
      .padding(16)
    }
    .environment(\._accessibilityReduceMotion, true)
    .environment(model)
    .background(Palette.page)
    TamokSnapshot.assert(scene, named: "\(mode.rawValue)-\(appearance.rawValue)", appearance: appearance, height: 780)
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func noAgents(appearance: TamokSnapshot.Appearance) {
    let empty = AsciiEmptyState(message: "No agents running on your machines.") {}
      .padding(16)
      .background(Palette.page)
      .environment(\._accessibilityReduceMotion, true)
    TamokSnapshot.assert(empty, named: appearance.rawValue, appearance: appearance, height: 394)
  }
}
