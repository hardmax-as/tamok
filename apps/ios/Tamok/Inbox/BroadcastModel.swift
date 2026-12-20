import Foundation
import Observation
import TamokClient
import TamokProtocol

struct BroadcastRecipient: Identifiable, Equatable {
  let key: HostSessionKey
  let liveID: UUID
  let revision: UUID
  let host: String
  let title: String
  let folder: String?
  let repo: String?
  let state: SessionState
  var id: String {
    key.text
  }

  static func candidates(in inbox: MergedInbox, live: [String: UUID]) -> [Self] {
    let repeatedNames = Set(Dictionary(grouping: inbox.hosts, by: \.name).filter { $0.value.count > 1 }.keys)
    return inbox.originals.values.compactMap { origin -> Self? in
      let row = origin.session
      guard let liveID = live[origin.hostId], let revision = row.broadcastRevision, let state = row.broadcastState,
            let host = inbox.host(id: origin.hostId) else { return nil }
      let name = repeatedNames.contains(host.name) ? "\(host.name) (\(host.id))" : host.name
      return Self(
        key: HostSessionKey(hostId: host.id, sessionId: row.id),
        liveID: liveID,
        revision: revision,
        host: name,
        title: row.title,
        folder: row.cwd,
        repo: row.repoRoot,
        state: state
      )
    }.sorted { ($0.host, $0.title, $0.id) < ($1.host, $1.title, $1.id) }
  }
}

@Observable
final class BroadcastModel {
  enum Filter: String, CaseIterable {
    case all = "All states"
    case failed = "Stopped on error"
    case idle = "Idle"
    case input = "Needs you"

    func includes(_ state: SessionState) -> Bool {
      switch self {
      case .all: true
      case .failed: state == .failed
      case .idle: state == .idle || state == .done
      case .input: state == .needsYou(reason: .input)
      }
    }
  }

  enum Outcome: Equatable {
    case sent
    case skipped(String)
    case failed(String)
  }

  struct Review {
    let message: String
    let recipients: [BroadcastRecipient]
  }

  enum Phase {
    case selecting
    case review(Review)
    case sending(Review)
    case results(Review)
  }

  static let saved = ["Continue", "Rebase on main and push", "Status?"]
  private var leftForeground = false
  var message = ""
  var filter = Filter.all
  var host: String?
  var folder: String?
  private(set) var selection: [String: UUID] = [:]
  private(set) var phase = Phase.selecting
  private(set) var outcomes: [String: Outcome] = [:]

  func visible(_ rows: [BroadcastRecipient]) -> [BroadcastRecipient] {
    rows.filter { row in
      filter.includes(row.state) && (host == nil || host == row.key.hostId)
        && (folder == nil || folder == row.folder || folder == row.repo)
    }
  }

  func toggle(_ row: BroadcastRecipient) {
    if selection[row.id] == row.revision {
      selection.removeValue(forKey: row.id)
    } else {
      selection[row.id] = row.revision
    }
  }

  func selectVisible(_ rows: [BroadcastRecipient]) {
    for row in visible(rows) {
      selection[row.id] = row.revision
    }
  }

  func selected(_ rows: [BroadcastRecipient]) -> [BroadcastRecipient] {
    rows.filter { selection[$0.id] == $0.revision }
  }

  func review(_ rows: [BroadcastRecipient]) {
    let recipients = selected(rows)
    guard case .selecting = phase, BroadcastMessage.isValid(message), !recipients.isEmpty else { return }
    phase = .review(Review(message: message, recipients: recipients))
  }

  func edit() {
    guard case .review = phase else { return }
    phase = .selecting
  }

  func leaveForeground() {
    switch phase {
    case .review: edit()
    case .sending: leftForeground = true
    default: break
    }
  }

  /// Consumes the confirmation before the first suspension. The result screen has no replay action.
  func confirm(send: (BroadcastRecipient, String) async -> Outcome) async {
    guard case let .review(review) = phase else { return }
    phase = .sending(review)
    for recipient in review.recipients {
      if leftForeground {
        outcomes[recipient.id] = .skipped("The app left the foreground.")
      } else {
        outcomes[recipient.id] = await send(recipient, review.message)
      }
    }
    phase = .results(review)
  }
}
