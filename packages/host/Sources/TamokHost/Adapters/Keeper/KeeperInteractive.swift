#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
import TamokProtocol

extension KeeperSource: InteractiveSource {
  func attach(_ session: String, instance: UUID) async throws -> any InteractiveTerminal {
    guard let target = monitor.keyboardTarget(for: session, instance: instance),
          let handle = directory.connect(
            target.endpoint, name: session, request: .keyboardClaim(peer: target.peer, notify: target.notify)
          )
    else { throw SourceError.stalePrompt }
    switch await KeeperInput.receipt(handle) {
    case [1, 0x47, 0, 0]:
      guard monitor.keyboardTarget(for: session, instance: instance)?.endpoint == target.endpoint
      else { throw SourceError.stalePrompt }
      return KeeperInteractive(
        handle: handle, directory: directory, endpoint: target.endpoint, name: session, notices: target.notify
      )
    case [1, 0x42, 0, 0]: throw SourceError.readOnly("Another pane controls terminal input.")
    default: throw SourceError.notSupported
    }
  }
}

/// This verified descriptor belongs to one keeper and one terminal grant. The host serializes
/// turns. The keeper can reply to S only after consuming the preceding complete I frame. A grant
/// claimed with notices also carries at most one U frame per S reply.
final class KeeperInteractive: InteractiveTerminal {
  let handle: FileHandle
  let directory: KeeperDirectory
  let endpoint: KeeperDirectory.Endpoint
  let name: String
  let notices: Bool
  private let checkedGrid = Mutex<TerminalGrid?>(nil)

  init(
    handle: FileHandle,
    directory: KeeperDirectory,
    endpoint: KeeperDirectory.Endpoint,
    name: String,
    notices: Bool = false
  ) {
    self.handle = handle
    self.directory = directory
    self.endpoint = endpoint
    self.name = name
    self.notices = notices
  }

  func input(_ bytes: Data) throws {
    guard !bytes.isEmpty, bytes.count <= TerminalTurn.inputLimit else { throw SourceError.notSupported }
    var frame = Data([1, 0x49, UInt8(bytes.count >> 8), UInt8(truncatingIfNeeded: bytes.count)])
    frame.append(bytes)
    try sendFrame(frame)
  }

  func screen() async throws -> TerminalGrid {
    checkedGrid.withLock { $0 = nil }
    return try await readGrid()
  }

  func inputScreen() async throws -> String?? {
    let grid = try await readGrid()
    checkedGrid.withLock { $0 = grid }
    guard grid.isSupported, let vt = String(data: grid.vt, encoding: .utf8) else {
      return .some(nil)
    }
    return .some(vt)
  }

  func consumeCheckedGrid() -> TerminalGrid? {
    checkedGrid.withLock { grid in
      defer { grid = nil }
      return grid
    }
  }

  /// The keeper notices output only after it reaches the grid, so the next S reply includes it.
  func change(until deadline: ContinuousClock.Instant) async throws -> Bool {
    guard notices else { return try await pollChange(until: deadline) }
    guard directory.contains(endpoint, name: name) else { throw SourceError.stalePrompt }
    return try await KeeperScreen.notice(handle, until: deadline)
  }

  private func readGrid() async throws -> TerminalGrid {
    try Task.checkCancellation()
    try sendFrame(Data([1, 0x53, 0, 0]))
    return try await KeeperScreen.grid(handle, oneShot: false, notices: notices)
  }

  private func sendFrame(_ frame: Data) throws {
    guard directory.contains(endpoint, name: name),
          frame.withUnsafeBytes({ send(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }) == frame.count
    else { throw SourceError.stalePrompt }
  }
}
