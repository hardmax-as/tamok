import Foundation
import TamokProtocol

/// One parked or snoozed session (TAM-138), by wire session id.
struct ParkedSession: Codable, Equatable, Sendable {
  var parking: SessionParking
  /// Parked while it had failed. That failure does not bring it back; a later one does.
  var parkedWhileFailed: Bool
}

/// Parked and snoozed sessions in `parking.json` (0600) in the host's data directory, so they survive a restart.
struct ParkingFile: Sendable {
  static let maxEntries = 1000
  let url: URL

  init(directory: URL) {
    url = directory.appending(path: "parking.json")
  }

  func load() -> [String: ParkedSession] {
    guard let data = try? Data(contentsOf: url),
          let entries = try? WireCoding.decoder().decode([String: ParkedSession].self, from: data) else { return [:] }
    return entries
  }

  func save(_ entries: [String: ParkedSession]) {
    guard let data = try? WireCoding.wireEncoder().encode(entries) else { return }
    try? SecureFile.write(data, to: url)
  }
}

extension SessionRegistry {
  /// How long an entry outlives its session, for a terminal that disappears from discovery and comes back.
  static let parkedSessionGrace: TimeInterval = 7 * 24 * 60 * 60
  /// The furthest a snooze may reach.
  static let maxSnooze: TimeInterval = 30 * 24 * 60 * 60

  /// Hides a session from every paired device's inbox until `until`, or until unparked when nil. Never touches the
  /// agent: no input, no signal.
  func park(sessionID: String, until: Date?) async throws {
    guard let session = merged[sessionID] else { throw SourceError.unknownSession(sessionID) }
    if case .needsYou = session.state {
      throw WireError(code: .refused, message: "This session needs you. Answer it before parking it.")
    }
    let current = now()
    if let until, until <= current || until.timeIntervalSince(current) > Self.maxSnooze {
      throw WireError(code: .refused, message: "Choose a snooze time within the next 30 days.")
    }
    guard parked[sessionID] != nil || parked.count < ParkingFile.maxEntries else {
      throw WireError(code: .tooLarge, message: "Too many parked sessions. Unpark some first.")
    }
    parked[sessionID] = ParkedSession(
      parking: SessionParking(since: current, until: until),
      parkedWhileFailed: session.state == .failed
    )
    parkingFile?.save(parked)
    await recompute()
  }

  /// Shows a parked or snoozed session again. Unparking a session that is not parked succeeds.
  func unpark(sessionID: String) async {
    guard parked.removeValue(forKey: sessionID) != nil else { return }
    parkingFile?.save(parked)
    await recompute()
  }

  /// Marks every session as parkable and attaches its parking. Clears an entry when its snooze ends, when the agent
  /// needs the user (a permission, question or input prompt), or when it fails after being parked.
  func decorateParking(_ next: inout [String: SessionSummary], at current: Date) {
    var changed = false
    for id in next.keys {
      next[id]?.capabilities.insert(.park)
    }
    for (id, var entry) in parked {
      guard var session = next[id] else {
        let missing = parkedMissingSince[id] ?? current
        parkedMissingSince[id] = missing
        if current.timeIntervalSince(missing) > Self.parkedSessionGrace {
          parked[id] = nil
          parkedMissingSince[id] = nil
          changed = true
        }
        continue
      }
      parkedMissingSince[id] = nil
      let failed = session.state == .failed
      let needsYou = if case .needsYou = session.state {
        true
      } else {
        false
      }
      let ended = entry.parking.until.map { $0 <= current } ?? false
      if needsYou || ended || (failed && !entry.parkedWhileFailed) {
        parked[id] = nil
        changed = true
        continue
      }
      if entry.parkedWhileFailed, !failed {
        entry.parkedWhileFailed = false
        parked[id] = entry
        changed = true
      }
      session.parking = entry.parking
      next[id] = session
    }
    if changed {
      parkingFile?.save(parked)
    }
  }
}
