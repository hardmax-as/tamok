import Foundation
import TamokProtocol

/// Validation and caps for `--parent <session-id>` metadata (TAM-246).
public enum ParentSessionID {
  public static let maxBytes = 256

  /// Returns `raw` when it is a non-empty, control-free, whitespace-free session id within `maxBytes`, else nil.
  public static func validate(_ raw: String) -> String? {
    guard !raw.isEmpty, raw.utf8.count <= maxBytes, !raw.unicodeScalars.contains(where: { scalar in
      scalar.value <= 0x20 || (0x7F ... 0x9F).contains(scalar.value)
    }) else { return nil }
    return raw
  }
}

/// Persists child→parent session links in `parent-sessions.json` (0600) and auto-prunes ended children (TAM-246).
/// Pure metadata only: never writes to any session.
struct ParentSessionStore: Sendable {
  static let maxEntries = 1000
  /// How long a freshly started child link waits to be discovered before pruning if the start never appeared.
  static let pendingDiscoveryGrace: TimeInterval = 30

  private(set) var links: [String: String] = [:]
  private var pendingUntil: [String: Date] = [:]
  private let fileURL: URL?

  init(directory: URL? = nil) {
    fileURL = directory?.appending(path: "parent-sessions.json")
    links = Self.load(from: fileURL)
  }

  func parent(of childId: String) -> String? {
    links[childId]
  }

  /// Records `childId -> parentId`, rejecting invalid ids, self-links, cycles and excess entries.
  mutating func record(childId: String, parentId: String, isLive: Bool, at current: Date) throws {
    guard let child = ParentSessionID.validate(childId), let parent = ParentSessionID.validate(parentId) else {
      throw WireError(code: .refused, message: "Invalid parent session id.")
    }
    guard child != parent else {
      throw WireError(code: .refused, message: "A session cannot be its own parent.")
    }
    guard !wouldCycle(child: child, parent: parent) else {
      throw WireError(code: .refused, message: "Parent link would form a cycle.")
    }
    guard links[child] != nil || links.count < Self.maxEntries else {
      throw WireError(code: .tooLarge, message: "Too many parent session links.")
    }
    links[child] = parent
    pendingUntil[child] = isLive ? nil : current.addingTimeInterval(Self.pendingDiscoveryGrace)
    save()
  }

  /// Stamps `parentSessionId` onto live children and auto-prunes any child that is no longer running.
  mutating func apply(to next: inout [String: SessionSummary], at current: Date) {
    var changed = false
    for (child, parent) in links {
      if var session = next[child] {
        pendingUntil[child] = nil
        if child != parent {
          session.parentSessionId = parent
          next[child] = session
        }
      } else if let deadline = pendingUntil[child], deadline > current {
        continue
      } else {
        links.removeValue(forKey: child)
        pendingUntil.removeValue(forKey: child)
        changed = true
      }
    }
    if changed {
      save()
    }
  }

  private func wouldCycle(child: String, parent: String) -> Bool {
    var cursor: String? = parent
    var seen: Set<String> = [child]
    while let current = cursor {
      if !seen.insert(current).inserted {
        return true
      }
      cursor = links[current]
    }
    return false
  }

  private static func load(from url: URL?) -> [String: String] {
    guard let url, let data = try? Data(contentsOf: url),
          let raw = try? WireCoding.decoder().decode([String: String].self, from: data)
    else { return [:] }
    var clean: [String: String] = [:]
    for (child, parent) in raw.sorted(by: { $0.key < $1.key }) {
      guard clean.count < maxEntries,
            let validChild = ParentSessionID.validate(child),
            let validParent = ParentSessionID.validate(parent),
            validChild != validParent
      else { continue }
      clean[validChild] = validParent
    }
    return clean
  }

  private func save() {
    guard let fileURL, let data = try? WireCoding.wireEncoder().encode(links) else { return }
    try? SecureFile.write(data, to: fileURL)
  }
}

public extension SessionRegistry {
  /// Validates an optional `--parent` id against currently live local sessions. Pure read.
  func validateOptionalParent(_ rawParentId: String?) throws -> String? {
    guard let rawParentId else { return nil }
    guard let valid = ParentSessionID.validate(rawParentId) else {
      throw WireError(
        code: .refused,
        message: "Invalid --parent session id (must be 1-\(ParentSessionID.maxBytes) printable non-whitespace bytes)."
      )
    }
    guard merged[valid] != nil else {
      throw WireError(
        code: .refused,
        message: "Parent session \(valid) does not exist or is not live. Run tamok ls to see live sessions."
      )
    }
    return valid
  }

  /// Links a newly started child session to its validated live parent and publishes the updated summary.
  func linkParent(childId: String, parentId: String) async throws {
    try parentLinks.record(childId: childId, parentId: parentId, isLive: merged[childId] != nil, at: now())
    await recompute()
  }

  func parentSessionId(for childId: String) -> String? {
    parentLinks.parent(of: childId)
  }
}
