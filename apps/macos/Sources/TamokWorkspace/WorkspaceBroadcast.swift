import Foundation
import Observation
import TamokClient
import TamokProtocol

struct WorkspaceBroadcastRecipient: Identifiable, Equatable {
  let id: HostSessionKey
  let hostName: String
  let title: String
  let revision: UUID
  let liveID: UUID

  init?(host: WorkspaceHost, session: SessionSummary) {
    guard host.enabled, host.store.connection.isLive, let liveID = host.store.liveID,
          session.broadcastState != nil, let revision = session.broadcastRevision else { return nil }
    id = HostSessionKey(hostId: host.id, sessionId: session.id)
    hostName = host.identity.name
    title = VTSanitizer.plainText(session.title)
    self.revision = revision
    self.liveID = liveID
  }

  var address: String {
    "\(hostName) · \(VTSanitizer.plainText(id.sessionId))"
  }

  /// Strips any embedded endpoint URL suffix (`host (https://...)`) so sidebar recipient rows fit cleanly on one line.
  static func compactAddress(hostName: String, sessionId: String) -> String {
    let shortHost: String = if let range = hostName.range(of: " (http") {
      String(hostName[..<range.lowerBound])
    } else {
      hostName
    }
    return "\(shortHost) · \(VTSanitizer.plainText(sessionId))"
  }

  var compactAddress: String {
    Self.compactAddress(hostName: hostName, sessionId: id.sessionId)
  }
}

@Observable
final class WorkspaceBroadcast {
  enum Phase { case selecting, composing, sending, finished, cancelled }
  enum Delivery: Equatable { case queued, sending, sent, failed(String) }

  var text = ""
  private(set) var phase = Phase.selecting
  private(set) var selection: [HostSessionKey: WorkspaceBroadcastRecipient] = [:]
  private(set) var recipients: [WorkspaceBroadcastRecipient] = []
  private(set) var delivery: [HostSessionKey: Delivery] = [:]
  private var interrupted = false

  static func offers(in workspace: Workspace) -> [WorkspaceBroadcastRecipient] {
    workspace.hosts.flatMap { host in
      host.store.sessions.values.compactMap { WorkspaceBroadcastRecipient(host: host, session: $0) }
    }.sorted { ($0.hostName, $0.title, $0.id.text) < ($1.hostName, $1.title, $1.id.text) }
  }

  func select(_ recipient: WorkspaceBroadcastRecipient, selected: Bool) {
    guard phase == .selecting else { return }
    selection[recipient.id] = selected ? recipient : nil
  }

  func selected(from offers: [WorkspaceBroadcastRecipient]) -> [WorkspaceBroadcastRecipient] {
    offers.filter { selection[$0.id] == $0 }
  }

  func compose(in workspace: Workspace) {
    guard phase == .selecting else { return }
    let chosen = selected(from: Self.offers(in: workspace))
    guard !chosen.isEmpty else { return }
    recipients = chosen
    phase = .composing
  }

  var canSend: Bool {
    phase == .composing && BroadcastMessage.isValid(text)
  }

  func dismiss() {
    if phase == .composing {
      phase = .cancelled
    }
    stopPending()
  }

  func stopPending() {
    if phase == .sending {
      interrupted = true
    }
  }

  func confirm(in workspace: Workspace, active: () -> Bool) async {
    guard canSend, active() else { return }
    let message = text
    phase = .sending
    delivery = Dictionary(uniqueKeysWithValues: recipients.map { ($0.id, .queued) })
    for row in recipients {
      guard !interrupted, active() else {
        delivery[row.id] = .failed("Workspace left the foreground.")
        continue
      }
      guard let host = workspace.host(row.id.hostId), let connection = host.connection,
            let session = host.store.sessions[row.id.sessionId],
            WorkspaceBroadcastRecipient(host: host, session: session) == row
      else {
        delivery[row.id] = .failed("Session changed or disconnected.")
        continue
      }
      delivery[row.id] = .sending
      do {
        try await connection.broadcast(message, sessionId: row.id.sessionId, revision: row.revision, liveID: row.liveID)
        delivery[row.id] = .sent
      } catch {
        delivery[row.id] = .failed(VTSanitizer.plainText(error.message))
      }
    }
    phase = .finished
  }
}
