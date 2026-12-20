import Foundation

/// A session's id in the app once several machines are paired (TAM-55): the machine's `HostRecord.id` plus the
/// session id that machine reported. Two machines can report the same session id (the same zmx session name, or
/// two fixture hosts), so everything the app keeps across hosts (navigation, pins, push routing) uses this key;
/// what goes to a host is always the plain `sessionId`.
///
/// The text form is `<hostId>/<sessionId>`. Host ids never contain "/", so the first "/" splits it.
public nonisolated struct HostSessionKey: Hashable, Sendable, CustomStringConvertible {
  public static let separator: Character = "/"

  public let hostId: String
  public let sessionId: String

  public init(hostId: String, sessionId: String) {
    self.hostId = hostId
    self.sessionId = sessionId
  }

  /// Parses `<hostId>/<sessionId>`; nil when either part is empty.
  public init?(_ text: String) {
    guard let index = text.firstIndex(of: Self.separator) else { return nil }
    let host = String(text[..<index])
    let session = String(text[text.index(after: index)...])
    guard !host.isEmpty, !session.isEmpty else { return nil }
    self.init(hostId: host, sessionId: session)
  }

  public var text: String {
    "\(hostId)\(Self.separator)\(sessionId)"
  }

  public var description: String {
    text
  }

  /// A stored set of plain session ids (pins from before TAM-55) moved under `hostId`, the machine they all
  /// belonged to. Run once, when the single pairing is migrated.
  public static func namespaced(storedSet stored: String, hostId: String) -> String {
    let ids = StoredSet.decode(stored)
    return StoredSet.encode(Set(ids.map { HostSessionKey(hostId: hostId, sessionId: $0).text }))
  }
}
