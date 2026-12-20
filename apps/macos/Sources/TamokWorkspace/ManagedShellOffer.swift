import Foundation
import TamokClient
import TamokProtocol

/// A directory on one authenticated socket. A reconnect must read new options, even at the same endpoint.
struct ManagedShellDestination: Equatable {
  let liveID: UUID
  let place: StartPlace
}

struct ManagedShellOffer {
  let host: WorkspaceHost
  let destination: ManagedShellDestination
  let shell: String

  func matches(_ current: WorkspaceHost?, destination selected: ManagedShellDestination?) -> Bool {
    current === host && host.canStartManagedShell && selected == destination
  }

  func start(in workspace: Workspace) async throws(ConnectionError) -> StartSessionResult {
    guard matches(workspace.host(host.id), destination: host.shellDestination(for: destination.place)),
          let connection = host.connection,
          await (try? host.readManagedShell(at: destination)) == shell,
          matches(workspace.host(host.id), destination: host.shellDestination(for: destination.place))
    else {
      throw .server(WireError(code: .refused, message: "Managed shell start is unavailable for this selection."))
    }
    return try await connection.startManagedShell(place: destination.place, shell: shell, requestId: UUID().uuidString)
  }
}
