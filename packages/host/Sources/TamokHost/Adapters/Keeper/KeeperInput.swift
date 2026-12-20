#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

enum KeeperInput {
  static let noGrant = refused("rosta did not grant control. Your text was not sent.")
  static let ptyBusy = refused("rosta could not write to the shell.")
  static let uncertain = WireError(
    code: .adapterFailed,
    message: "Delivery is unconfirmed. Check the shell before sending again."
  )

  private static func refused(_ reason: String) -> WireError {
    WireError(code: .refused, message: reason, noSessionInput: true)
  }

  static func payload(_ text: String) throws -> [UInt8] {
    guard text.utf8.count < 1024 else {
      throw WireError(
        code: .tooLarge,
        message: "Managed shell commands may contain up to 1023 UTF-8 bytes.",
        noSessionInput: true
      )
    }
    guard !text.isEmpty, text.utf8.allSatisfy({ $0 == 9 || $0 == 10 || ($0 >= 32 && $0 != 127) }) else {
      throw refused("Managed Send permits text, tabs and newlines only.")
    }
    return Array(text.utf8)
  }

  @concurrent
  static func deliver(_ bytes: [UInt8], to handle: FileHandle, isCurrent: @Sendable () -> Bool) async throws {
    let fd = handle.fileDescriptor
    guard await receipt(handle) == [1, 0x47, 0, 0], !Task.isCancelled, isCurrent() else { throw noGrant }
    // Only the complete payload can reach the PTY. Closing a partial request discards it.
    try await TerminalInputCheck.verify()
    guard send(fd, bytes, bytes.count, 0) == bytes.count else {
      throw refused("rosta did not receive the complete command. Your text was not sent.")
    }
    switch await receipt(handle) {
    case [1, 0x54, 0, 0]: return
    case [1, 0x46, 0, 0]: throw ptyBusy
    default: throw uncertain
    }
  }

  @concurrent
  static func receipt(_ handle: FileHandle, length: Int = 4) async -> [UInt8]? {
    let deadline = ContinuousClock.now + .seconds(2)
    var bytes: [UInt8] = []
    while !Task.isCancelled, ContinuousClock.now < deadline {
      var buffer = [UInt8](repeating: 0, count: length - bytes.count)
      let count = PlatformC.read(handle.fileDescriptor, &buffer, buffer.count)
      if count > 0 {
        bytes.append(contentsOf: buffer.prefix(count))
        if bytes.count == length {
          return bytes
        }
      } else if count < 0, errno == EINTR {
        continue
      } else if count < 0, errno == EAGAIN {
        await KeeperScreen.waitForReadability(handle, until: deadline)
      } else {
        return nil
      }
    }
    return nil
  }
}
