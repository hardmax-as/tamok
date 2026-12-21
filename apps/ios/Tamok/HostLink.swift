import Foundation
import Observation
import TamokClient
import TamokProtocol

/// One machine the app talks to (TAM-55): a paired host or a simulated demo machine, with its own store,
/// connection (independent reconnect and backoff) and client. Nothing from one machine's store is shown as
/// another's.
@Observable
final class HostLink: Identifiable {
  let id: String
  /// The stored pairing; nil for a demo machine.
  private(set) var record: HostRecord?
  let demoProfile: DemoProfile?
  let store: HostStore
  @ObservationIgnored let connection: HostConnection
  @ObservationIgnored let client: ConnectionHostClient
  @ObservationIgnored let retry: ConnectionRetry

  init(id: String, record: HostRecord?, demoProfile: DemoProfile?, store: HostStore, connection: HostConnection) {
    self.id = id
    self.record = record
    self.demoProfile = demoProfile
    self.store = store
    self.connection = connection
    client = ConnectionHostClient(connection: connection)
    retry = ConnectionRetry(store: store) { await connection.retryNow(forceSnapshot: true) }
  }

  var isDemo: Bool {
    demoProfile != nil
  }

  var isPairedHandoffHost: Bool {
    record != nil
  }

  func makeHandoffClient() -> (any SessionHandoffClientProtocol)? {
    record.map { SessionHandoffClient(record: $0, writeGate: store.writeGate) }
  }

  /// The user's name for the machine, else the name it gave at pairing, else its address.
  var name: String {
    record?.name ?? demoProfile?.hostName ?? "Host"
  }

  func update(_ record: HostRecord) {
    self.record = record
  }

  func start() {
    let connection = connection
    Task { await connection.start() }
  }

  func stop() {
    let connection = connection
    Task { await connection.stop() }
  }

  var sessionSearchHost: SessionSearchHost {
    SessionSearchHost(id: id, name: name, connection: connection, store: store)
  }

  var inboxHost: InboxHost {
    InboxHost(id: id, name: name)
  }

  var inboxSource: HostInboxSource {
    HostInboxSource(host: inboxHost, sessions: Array(store.sessions.values), catalog: store.repoCatalog)
  }

  /// Every name a push from this machine may carry, and the preview key it seals with.
  var routingHost: PushRoutingHost {
    let names = [record?.hostName, record?.displayName, store.hostStatus?.hostName, demoProfile?.hostName]
    return PushRoutingHost(
      id: id, names: names.compactMap(\.self), pushKeyId: record?.pushKeyId, sessionIds: Array(store.sessions.keys)
    )
  }
}
