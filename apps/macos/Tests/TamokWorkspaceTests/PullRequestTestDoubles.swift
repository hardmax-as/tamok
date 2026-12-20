import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

final class TestClock {
  private var time = Date(timeIntervalSinceReferenceDate: 800_000_000)

  func read() -> Date {
    time
  }

  func advance(_ seconds: TimeInterval) {
    time = time.addingTimeInterval(seconds)
  }
}

/// Answers each repository from a queue; records every call. Its state lives on the main actor, like the tests.
@MainActor
final class FakeLookup: PullRequestLookup {
  var answers: [String: [[String: PullRequestBadge]?]] = [:]
  var calls: [String] = []
  var onLookup: (@MainActor () -> Void)?

  nonisolated func pullRequests(repository: String) async -> [String: PullRequestBadge]? {
    await MainActor.run {
      calls.append(repository)
      onLookup?()
      guard var queue = answers[repository], !queue.isEmpty else { return nil }
      let answer = queue.removeFirst()
      answers[repository] = queue
      return answer
    }
  }
}

struct OneRecord: WorkspaceRecordStoring {
  let endpoint: HostEndpoint

  func load() -> [SavedWorkspaceHost] {
    let record = HostRecord(
      id: "this-host", endpoint: endpoint, deviceId: "workspace", token: "fixture", hostName: "Host", pairedAt: Date()
    )
    return [SavedWorkspaceHost(id: record.id, endpoint: endpoint, record: record)]
  }

  func save(_: HostRecord) {}
  func delete(id _: String) {}
}

/// A host that answers settings reads and saves `githubLookups` like the real one.
final class SettingsServer {
  var lookups: Bool?
  var undecided: Bool
  var refuseWrites = false
  var changes: [SettingChange] = []
  /// The sessions the host's snapshot lists.
  var sessions: [SessionSummary] = []

  init(lookups: Bool?, undecided: Bool) {
    self.lookups = lookups
    self.undecided = undecided
  }

  var settings: HostSettings {
    HostSettings(
      hostName: "Host", pushEnabled: false, pushDone: false, pushPreview: false, pushLimits: false,
      njunisEnabled: false, githubLookups: lookups ?? false, githubLookupsUndecided: undecided, asOf: Date()
    )
  }

  func respond(_ frame: ClientFrame, queue: FrameQueue<ServerFrame>) async {
    switch frame {
    case .hello:
      await queue.push(.snapshot(seq: 1, sessions: sessions))
    case let .ping(nonce):
      await queue.push(.pong(nonce: nonce))
    case let .readSettings(id):
      await queue.push(.settings(settings))
      await queue.push(.writeResult(requestId: id, error: nil))
    case let .updateSettings(id, changes):
      guard !refuseWrites else {
        await queue.push(.writeResult(requestId: id, error: WireError(code: .refused, message: "Refused.")))
        return
      }
      self.changes += changes
      for change in changes where change.key == HostSettingKey.githubLookups {
        if case let .bool(value) = change.value {
          lookups = value
          undecided = false
        }
      }
      await queue.push(.settings(settings))
      await queue.push(.writeResult(requestId: id, error: nil))
    default:
      break
    }
  }
}

nonisolated struct SettingsTransport: HostTransport {
  let server: SettingsServer
  let queue = FrameQueue<ServerFrame>()

  func connect() async throws(ConnectionError) {}
  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    await server.respond(frame, queue: queue)
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    guard let frame = await queue.next() else { throw .closed }
    return frame
  }

  func close() async {
    await queue.close()
  }
}
