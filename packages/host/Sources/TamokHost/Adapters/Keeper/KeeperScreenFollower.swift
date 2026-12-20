import Foundation
import TamokProtocol

extension KeeperSource: ScreenFollowingSource {
  /// One S 0 1 change watch per subscriber, on keepers that offer it.
  func followScreen(sessionID: String) -> (any ScreenFollower)? {
    guard let endpoint = monitor.changeEndpoint(for: sessionID),
          let handle = directory.connect(endpoint, name: sessionID, request: .changeWatch) else { return nil }
    return KeeperScreenFollower(handle: handle, directory: directory, endpoint: endpoint, name: sessionID)
  }
}

/// The keeper sends a grid at once, then one U frame per change after each grid it sent. Only the
/// follower's caller reads or writes the descriptor, one call at a time.
struct KeeperScreenFollower: ScreenFollower {
  let handle: FileHandle
  let directory: KeeperDirectory
  let endpoint: KeeperDirectory.Endpoint
  let name: String

  func first() async throws -> ScreenSnapshot {
    try await snapshot(KeeperScreen.grid(handle, oneShot: false, notices: true))
  }

  func next(until deadline: ContinuousClock.Instant) async throws -> ScreenSnapshot? {
    guard directory.contains(endpoint, name: name) else { throw SourceError.stalePrompt }
    guard try await KeeperScreen.notice(handle, until: deadline) else { return nil }
    let request = Data([1, 0x53, 0, 0])
    guard directory.contains(endpoint, name: name),
          request.withUnsafeBytes({ send(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }) == request.count
    else { throw SourceError.stalePrompt }
    return try await snapshot(KeeperScreen.grid(handle, oneShot: false, notices: true))
  }

  func close() {
    try? handle.close()
  }

  private func snapshot(_ grid: TerminalGrid) throws -> ScreenSnapshot {
    guard let vt = String(data: grid.vt, encoding: .utf8) else { throw KeeperScreen.Invalid.response }
    return ScreenSnapshot(sessionId: name, columns: grid.columns, rows: grid.rows, vt: vt, capturedAt: Date())
  }
}
