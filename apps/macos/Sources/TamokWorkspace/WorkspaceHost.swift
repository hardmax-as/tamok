import Foundation
import Observation
import TamokClient
import TamokProtocol

@Observable
final class WorkspaceHost: Identifiable {
  /// Workspace shows CPU and memory per terminal, so its connections ask the host to sample (TAM-137). It also
  /// arranges this Mac's places into the host's inbox groups (TAM-186).
  static let connectionConfiguration: HostConnection.Configuration = {
    var configuration = HostConnection.Configuration()
    configuration.wantsResources = true
    configuration.wantsGroups = true
    return configuration
  }()

  let identity: InboxHost
  var id: String {
    identity.id
  }

  let terminalSocket: (() -> URLSessionWebSocketTask)?
  let handoffClientFactory: (@Sendable () -> any SessionHandoffClientProtocol)?
  let endpoint: HostEndpoint?
  let store = HostStore()
  let remembered: Bool
  let connection: HostConnection?
  var canConnect: Bool {
    connection != nil
  }

  var isPairedHandoffHost: Bool {
    endpoint != nil && canConnect && handoffClientFactory != nil
  }

  private var verifiedShellLiveID: UUID?
  private(set) var enabled = false
  private(set) var transitioning = false

  init(fixture: FixtureMachine) {
    terminalSocket = nil
    handoffClientFactory = nil
    remembered = false
    endpoint = nil
    identity = fixture.identity
    connection = HostConnection(store: store, deviceId: "fixture-workspace") { fixture.makeTransport() }
  }

  init(
    saved: SavedWorkspaceHost,
    remembered: Bool,
    session: URLSession,
    makeTransport: @escaping WorkspaceTransport.Factory = WorkspaceTransport.init(record:session:)
  ) {
    self.remembered = remembered
    endpoint = saved.endpoint
    let address = saved.endpoint.baseURL.absoluteString
    let name = VTSanitizer.plainText(String((saved.record?.hostName ?? "").prefix(64)))
    identity = InboxHost(id: saved.id, name: name.isEmpty ? address : "\(name) (\(address))")
    terminalSocket = saved.record.map { record in
      {
        let url = record.endpoint.webSocketURL.deletingLastPathComponent().appending(path: "terminal")
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.setValue("Bearer \(record.token)", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = WireLimits.maxFrameBytes
        return task
      }
    }
    if let record = saved.record {
      handoffClientFactory = { @Sendable () -> any SessionHandoffClientProtocol in
        SessionHandoffClient(record: record, session: session)
      }
    } else {
      handoffClientFactory = nil
    }
    let store = store
    connection = saved.record.map { record in
      HostConnection(
        store: store, deviceId: record.deviceId, wantsSizeControl: true, wantsTerminal: true,
        configuration: Self.connectionConfiguration
      ) {
        makeTransport(record, session)
      }
    }
  }

  var status: String {
    guard canConnect else { return "Keychain credential unavailable. Pair again using Add Remote Mac." }
    guard enabled else { return "Disconnected" }
    switch store.connection {
    case .idle, .connecting: return "Connecting…"
    case .live: return "Connected"
    case .reconnecting: return "Reconnecting…"
    case let .offline(_, reason): return "Offline. \(reason) Check the host and network."
    case .unauthorized: return "Pair again using Add Remote Mac."
    }
  }

  func setConnected(_ connected: Bool) async {
    guard let connection, connected != enabled else { return }
    transitioning = true
    defer { transitioning = false }
    enabled = connected
    if connected {
      await connection.start()
    } else {
      await connection.stop()
      store.reset()
    }
  }

  @ObservationIgnored private var wanted: Set<String> = []
  @ObservationIgnored private var subscribed: Set<String> = []
  @ObservationIgnored private var reconciling = false

  func readSessions(_ ids: Set<String>) {
    wanted = ids
    guard let connection, !reconciling, wanted != subscribed else { return }
    reconciling = true
    Task {
      // Recheck after every suspension, including rapid tab changes or a replacement pairing.
      while wanted != subscribed {
        if let removed = subscribed.subtracting(wanted).first {
          subscribed.remove(removed)
          await connection.unsubscribe(sessionId: removed)
        } else if let added = wanted.subtracting(subscribed).first {
          subscribed.insert(added)
          await connection.subscribe(sessionId: added)
        }
      }
      reconciling = false
    }
  }
}

extension WorkspaceHost {
  var shellPlaces: [StartPlace] {
    var seen = Set<String>()
    return (store.repoCatalog?.repos ?? []).flatMap { repo in
      ([repo.id] + (repo.worktrees ?? []).map(\.path)).compactMap {
        seen.insert($0).inserted ? StartPlace(repoId: repo.id, path: $0) : nil
      }
    }
  }

  var shellProbes: [ManagedShellDestination] {
    guard endpoint != nil, enabled, let liveID = store.liveID else { return [] }
    return (store.repoCatalog?.repos ?? []).map {
      ManagedShellDestination(liveID: liveID, place: StartPlace(repoId: $0.id, path: $0.id))
    }
  }

  func shellDestination(for place: StartPlace) -> ManagedShellDestination? {
    guard enabled, endpoint != nil, let liveID = store.liveID,
          let repo = store.repoCatalog?.repos.first(where: { $0.id == place.repoId }),
          repo.id == place.path || repo.worktrees?.contains(where: { $0.path == place.path }) == true
    else { return nil }
    return ManagedShellDestination(liveID: liveID, place: place)
  }

  func refreshManagedShell() async {
    let liveID = store.liveID
    for probe in shellProbes {
      guard !Task.isCancelled, store.liveID == probe.liveID else { return }
      do {
        _ = try await readManagedShell(at: probe)
        return // One valid directory answers for the host, including an absent capability.
      } catch let .server(error) where error.code == .refused {
        continue // A catalogued checkout can disappear before the host reads it.
      } catch {
        break
      }
    }
    if !Task.isCancelled, liveID == store.liveID {
      verifiedShellLiveID = nil
    }
  }

  func readManagedShell(at destination: ManagedShellDestination) async throws(ConnectionError) -> String? {
    let place = destination.place
    guard let connection, shellDestination(for: place) == destination else { return nil }
    let options = try await connection.readStartOptions(repoId: place.repoId, path: place.path)
    guard !Task.isCancelled, shellDestination(for: place) == destination else { return nil }
    guard let shell = options.managedShell, ["/bin/bash", "/bin/zsh"].contains(shell) else {
      verifiedShellLiveID = nil
      return nil
    }
    verifiedShellLiveID = destination.liveID
    return shell
  }

  var canStartManagedShell: Bool {
    guard let verifiedShellLiveID else { return false }
    return enabled && store.liveID == verifiedShellLiveID && store.repoCatalog?.repos.isEmpty == false
  }
}
