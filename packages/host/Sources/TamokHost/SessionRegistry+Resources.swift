import Foundation

public extension SessionRegistry {
  /// Per listed session, the processes whose subtrees make up the session (TAM-137), from each source's last
  /// `discover()`. Keyed by wire session id, like the snapshot; sessions no longer listed are left out.
  func processRoots() async -> [String: [Int32]] {
    var roots: [String: [Int32]] = [:]
    for source in sources {
      let prefix = source.id + ":"
      for (rawID, pids) in await source.processRoots() where !pids.isEmpty {
        let wireID = rawID.hasPrefix(prefix) ? rawID : prefix + rawID
        if merged[wireID] != nil {
          roots[wireID] = pids
        }
      }
    }
    return roots
  }
}
