import Foundation
import TamokClient
import TamokProtocol

/// Both the pairing POST and the authenticated socket use this in-memory session, which refuses
/// redirects so the pairing code and token reach only the selected host.
nonisolated enum WorkspaceNetwork {
  static func makeSession() -> URLSession {
    PrivateURLSession.make()
  }
}

/// A refused WebSocket upgrade can surface as HTTP 400. The host's read-only device
/// endpoint distinguishes a revoked credential from a host that is temporarily offline.
nonisolated struct WorkspaceTransport: HostTransport {
  typealias Factory = @Sendable (HostRecord, URLSession) -> any HostTransport

  let endpoint: HostEndpoint
  let token: String
  let session: URLSession
  let socket: WebSocketTransport

  init(record: HostRecord, session: URLSession) {
    self.init(endpoint: record.endpoint, token: record.token, session: session)
  }

  init(endpoint: HostEndpoint, token: String, session: URLSession) {
    self.endpoint = endpoint
    self.token = token
    self.session = session
    socket = WebSocketTransport(endpoint: endpoint, token: token, session: session)
  }

  func connect() async throws(ConnectionError) {
    var request = URLRequest(url: endpoint.baseURL.appending(path: "v1/device"), timeoutInterval: 15)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let response: URLResponse
    do {
      (_, response) = try await session.bytes(for: request)
    } catch {
      throw .transport("device check unavailable")
    }
    switch (response as? HTTPURLResponse)?.statusCode {
    case 401: throw .unauthorized
    case 403: throw .transport("host access denied")
    case 200, 404: try await socket.connect() // Earlier hosts may omit the device endpoint.
    default: throw .transport("device check unavailable")
    }
  }

  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    try await socket.send(frame)
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    try await socket.receive()
  }

  func close() async {
    await socket.close()
  }
}
