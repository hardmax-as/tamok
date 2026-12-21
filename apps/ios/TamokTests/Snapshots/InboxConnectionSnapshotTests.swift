import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The inbox while no machine is live: connecting, connecting for long, out of reach, retrying and offline, with one
/// machine and with several, and the full-width banner over the last known sessions.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct InboxConnectionSnapshotTests {
  enum Case: String, CaseIterable, Sendable {
    case connecting
    case slow
    case cantReach = "cant-reach"
    case retrying
    case offline
  }

  private static let now = Date(timeIntervalSince1970: 1_796_558_400)

  @Test(arguments: TamokSnapshot.Appearance.allCases, [DynamicTypeSize.large, .accessibility3])
  func oneMachine(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    for state in Case.allCases {
      let hosts = [Self.host("studio", state)]
      TamokSnapshot.assert(
        Self.page(hosts), named: "\(state.rawValue)-\(appearance.rawValue)-\(TamokSnapshot.name(size))",
        appearance: appearance, size: size, height: size.isAccessibilitySize ? 860 : 480
      )
    }
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func severalMachines(appearance: TamokSnapshot.Appearance) {
    for state in [Case.connecting, .cantReach] {
      let hosts = [Self.host("studio", state), Self.host("laptop", .cantReach)]
      TamokSnapshot.assert(
        Self.page(hosts), named: "\(state.rawValue)-\(appearance.rawValue)", appearance: appearance, height: 480
      )
    }
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, [DynamicTypeSize.large, .accessibility3])
  func banner(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    for state in [Case.cantReach, .retrying, .offline] {
      let header = InboxExpandedHeader(progress: 0) {
        ConnectionPills(hosts: [Self.host("studio", state)], isDemo: false, showsDetails: .constant(false))
      }
      .padding(.horizontal, 16)
      .environment(\.connectionNow, Self.now)
      .environment(\._accessibilityReduceMotion, true)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Palette.page)
      TamokSnapshot.assert(
        header, named: "\(state.rawValue)-\(appearance.rawValue)-\(TamokSnapshot.name(size))",
        appearance: appearance, size: size, height: size.isAccessibilitySize ? 420 : 150
      )
    }
  }

  // MARK: Helpers

  private static func page(_ hosts: [HostLink]) -> some View {
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: InMemoryHostRecordStore(), pushKeys: nil
    )
    model.setHosts(hosts)
    return InboxEmptyPage(hosts: hosts, openHistory: {}, top: {
      InboxExpandedHeader(progress: 0) {
        ConnectionPills(hosts: hosts, isDemo: false, showsDetails: .constant(false), compact: true)
      }
    })
    // The inbox scrolls, so the page always has its natural height.
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Palette.page)
    .environment(model)
    .environment(\.connectionNow, now)
    // A spinner's frame depends on when it is drawn; Reduce Motion shows a still mark.
    .environment(\._accessibilityReduceMotion, true)
  }

  private static func host(_ name: String, _ state: Case) -> HostLink {
    let store = HostStore()
    store.apply(.hostStatus(HostStatus(hostName: name, power: nil, asOf: now)))
    let reason = "Connection problem: timed out"
    let lost = ConnectionState.reconnecting(since: now - 20, attempt: 1)
    switch state {
    case .connecting:
      store.setConnection(.connecting, attempt: .running(since: now - 2, lastFailure: nil))
    case .slow:
      store.setConnection(.connecting, attempt: .running(since: now - 12, lastFailure: nil))
    case .cantReach:
      store.setConnection(lost, attempt: .waiting(until: now + 8, reason: reason))
    case .retrying:
      store.setConnection(lost, attempt: .running(since: now - 1, lastFailure: reason))
    case .offline:
      store.setConnection(.offline(since: now - 20, reason: "Network unavailable"), attempt: .noNetwork)
    }
    let connection = HostConnection(store: store, deviceId: "fixture", makeTransport: DemoHost().transportFactory())
    return HostLink(id: name, record: nil, demoProfile: nil, store: store, connection: connection)
  }
}
