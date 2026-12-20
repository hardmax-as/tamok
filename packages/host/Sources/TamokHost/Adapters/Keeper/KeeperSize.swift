#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Keeping this socket open reserves geometry at the keeper, including across host processes.
/// Dropping the last reference detaches the controller without a final resize.
struct KeeperSize: TerminalSizeGrant {
  let handle: FileHandle
  let directory: KeeperDirectory
  let endpoint: KeeperDirectory.Endpoint
  let name: String

  @concurrent
  func resize(columns: Int, rows: Int) async throws {
    guard directory.contains(endpoint, name: name) else { throw SizeControlError.expired }
    let frame = [1, 0x52, UInt8(columns), UInt8(rows)]
    guard send(handle.fileDescriptor, frame, frame.count, 0) == frame.count,
          await KeeperInput.receipt(handle) == [1, 0x54, 0, 0]
    else {
      throw SizeControlError.expired
    }
  }
}

extension KeeperSource: TerminalSizeSource {
  func takeSize(sessionID: String) async throws -> any TerminalSizeGrant {
    guard let (endpoint, peer) = monitor.controlTarget(for: sessionID, needs: .resize),
          let handle = directory.connect(endpoint, name: sessionID, request: .sizeClaim(peer: peer))
    else { throw SizeControlError.refused }
    switch await KeeperInput.receipt(handle) {
    case [1, 0x47, 0, 0]:
      return KeeperSize(handle: handle, directory: directory, endpoint: endpoint, name: sessionID)
    case [1, 0x42, 0, 0]: throw SizeControlError.busy
    default: throw SizeControlError.refused
    }
  }
}
