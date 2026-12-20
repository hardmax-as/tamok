import Foundation
import TamokProtocol

nonisolated struct InboxSurfaceSession: Codable, Hashable, Identifiable, Sendable {
  let id: String
  let title: String
  let machine: String
  let state: State

  enum State: String, Codable, CaseIterable {
    case needsYou, failed, working, done, idle, unknown

    var label: String {
      switch self {
      case .needsYou: "Needs you"
      case .failed: "Failed"
      case .working: "Working"
      case .done: "Done"
      case .idle: "Idle"
      case .unknown: "Unknown"
      }
    }

    init(_ state: SessionState) {
      switch state {
      case .working: self = .working
      case .needsYou: self = .needsYou
      case .failed: self = .failed
      case .idle: self = .idle
      case .done: self = .done
      case .unknown: self = .unknown
      }
    }
  }
}

/// The last local inbox of paired Macs. No transcripts, terminal output, addresses or credentials.
nonisolated struct InboxSnapshot: Codable, Equatable, Sendable {
  var machines: Set<String> = []
  /// Already ordered by the app so the shared file needs no session activity timestamps.
  var sessions: [InboxSurfaceSession] = []
  var refreshed: Date?

  var counts: [InboxSurfaceSession.State: Int] {
    sessions.reduce(into: [:]) { $0[$1.state, default: 0] += 1 }
  }

  var firstWaiting: InboxSurfaceSession? {
    sessions.first { $0.state == .needsYou }
  }

  var answer: String {
    guard refreshed != nil else { return "Open Tamok to load your inbox." }
    let count = counts[.needsYou, default: 0]
    guard let firstWaiting else { return "No sessions needed you at the last inbox update." }
    let subject = count == 1 ? "session needs" : "sessions need"
    return "\(count) \(subject) you. \(firstWaiting.title) on \(firstWaiting.machine) is first."
  }

  static let widgetKind = "com.hardmax.tamok.inbox"
  static let group = "group.com.hardmax.tamok.inbox"

  static func read() -> Self {
    let storage = InboxSnapshotStorage.shared
    storage.discardLegacy()
    return storage.read()
  }
}

nonisolated enum InboxDestination {
  static func url(session: String? = nil) -> URL? {
    var parts = URLComponents()
    parts.scheme = "tamok"
    parts.host = "inbox"
    parts.queryItems = session.map { [URLQueryItem(name: "session", value: $0)] }
    return parts.url
  }
}
