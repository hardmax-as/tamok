import SwiftUI
import TamokClient
import TamokProtocol
import WidgetKit

struct InboxSurfacePublisher: ViewModifier {
  @Environment(AppModel.self) private var model
  @State private var pending: Task<Void, Never>?

  private struct Revision: Equatable {
    let id: String
    let name: String
    let sequence: UInt64?
  }

  func body(content: Content) -> some View {
    let revisions = model.hosts.map { Revision(
      id: $0.id,
      name: InboxSurfaceLabels.machine($0.record),
      sequence: $0.store.lastSeq
    ) }
    content
      .onChange(of: revisions, initial: true) { _, _ in
        guard pending == nil else { return }
        pending = Task {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          publish()
          pending = nil
        }
      }
      .onChange(of: model.records.map(\.id), initial: true) { _, _ in publish() }
      .onChange(of: model.hosts.map(ObjectIdentifier.init), initial: true) { _, _ in
        model.activities.restore(hosts: model.hosts, paired: Set(model.records.map(\.id)))
      }
      .onDisappear {
        pending?.cancel()
        pending = nil
      }
  }

  private func publish() {
    let storage = InboxSnapshotStorage.shared
    let clearedLegacy = storage.discardLegacy()
    if Self.publish(hosts: model.hosts, paired: Set(model.records.map(\.id)), storage: storage) || clearedLegacy {
      WidgetCenter.shared.reloadTimelines(ofKind: InboxSnapshot.widgetKind)
    }
  }

  static func publish(hosts: [HostLink], paired: Set<String>, storage: InboxSnapshotStorage) -> Bool {
    let cached = storage.read()
    let reporting = hosts.filter { paired.contains($0.id) && $0.store.lastSeq != nil }
    let currentIDs = Set(reporting.map(\.id))
    let retainedIDs = cached.machines.intersection(paired).subtracting(currentIDs)
    let retained = cached.sessions.filter { row in
      HostSessionKey(row.id).map { retainedIDs.contains($0.hostId) } ?? false
    }
    // Order current sessions here. Keep each reconnecting machine's cached rows in their previous order.
    var current: [(row: InboxSurfaceSession, activity: Date)] = []
    for host in reporting {
      let machine = InboxSurfaceLabels.machine(host.record)
      for session in host.store.sessions.values {
        let row = InboxSurfaceSession(
          id: HostSessionKey(hostId: host.id, sessionId: PushReference.forSession(session.id)).text,
          title: InboxSurfaceLabels.session(session), machine: machine, state: .init(session.state)
        )
        current.append((row, ActivityTimeFormat.lastActivity(of: session)))
      }
    }
    current.sort { $0.activity == $1.activity ? $0.row.id < $1.row.id : $0.activity > $1.activity }
    let sessions = current.map(\.row) + retained
    let machines = currentIDs.union(retainedIDs)
    guard machines != cached.machines || sessions != cached.sessions else { return false }
    return storage.save(InboxSnapshot(machines: machines, sessions: sessions, refreshed: machines.isEmpty ? nil : .now))
  }
}
