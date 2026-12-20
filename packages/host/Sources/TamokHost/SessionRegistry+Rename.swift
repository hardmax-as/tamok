import Foundation
import TamokProtocol

/// User-assigned session titles in `session-titles.json` (0600) in the host's data directory so custom names
/// survive host restarts and sync across every paired device.
struct SessionTitlesFile: Sendable {
  static let maxEntries = 1000
  let url: URL

  init(directory: URL) {
    url = directory.appending(path: "session-titles.json")
  }

  func load() -> [String: String] {
    guard let data = try? Data(contentsOf: url),
          let entries = try? WireCoding.decoder().decode([String: String].self, from: data) else { return [:] }
    var valid: [String: String] = [:]
    for (id, raw) in entries {
      if let clean = SessionRename.sanitize(raw) {
        valid[id] = clean
      }
    }
    return valid
  }

  func save(_ entries: [String: String]) {
    guard let data = try? WireCoding.wireEncoder().encode(entries) else { return }
    try? SecureFile.write(data, to: url)
  }
}

extension SessionRegistry {
  /// Sets or clears a custom title for a discovered session across every paired device. Never touches the agent.
  func rename(sessionID: String, title: String?) async throws {
    guard merged[sessionID] != nil else { throw SourceError.unknownSession(sessionID) }
    if let clean = SessionRename.sanitize(title) {
      guard customTitles[sessionID] != nil || customTitles.count < SessionTitlesFile.maxEntries else {
        throw WireError(code: .tooLarge, message: "Too many custom session titles. Reset some first.")
      }
      customTitles[sessionID] = clean
    } else {
      customTitles.removeValue(forKey: sessionID)
    }
    customTitlesMissingSince[sessionID] = nil
    titlesFile?.save(customTitles)
    await recompute()
  }

  /// Applies custom titles to matching sessions and expires titles for sessions absent past the grace window.
  func decorateCustomTitles(_ next: inout [String: SessionSummary], at current: Date) {
    var changed = false
    for (id, title) in customTitles {
      if var session = next[id] {
        customTitlesMissingSince[id] = nil
        session.title = title
        next[id] = session
      } else {
        let missing = customTitlesMissingSince[id] ?? current
        customTitlesMissingSince[id] = missing
        if current.timeIntervalSince(missing) > Self.parkedSessionGrace {
          customTitles[id] = nil
          customTitlesMissingSince[id] = nil
          changed = true
        }
      }
    }
    if changed {
      titlesFile?.save(customTitles)
    }
  }
}
