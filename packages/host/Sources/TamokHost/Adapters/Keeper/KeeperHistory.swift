#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

extension KeeperSource {
  func terminalHistory(sessionID: String) async throws -> TerminalHistory? {
    try await terminalHistory(sessionID: sessionID, before: nil)
  }

  func terminalHistory(sessionID: String, before: TerminalHistoryCursor?) async throws -> TerminalHistory? {
    guard let (endpoint, token) = monitor.controlTarget(for: sessionID, needs: .readTerminalHistory)
    else { throw SourceError.notSupported }
    let instance = SHA256.hash(data: token).map { String(format: "%02x", $0) }.joined()
    if let before, !before.isValid || before.instance != instance {
      throw KeeperHistory.expired
    }
    guard let handle = directory.connect(
      endpoint, name: sessionID, request: .history(offset: before?.offset ?? 0, peer: token)
    ) else { throw SourceError.stalePrompt }
    defer { try? handle.close() }
    let page = try await KeeperHistory.read(handle, instance: instance, before: before?.offset)
    guard monitor.screenEndpoint(for: sessionID) == endpoint, directory.contains(endpoint, name: sessionID)
    else { throw SourceError.stalePrompt }
    return page
  }
}

enum KeeperHistory {
  static let expired = WireError(code: .stalePrompt, message: "History changed. Read the latest window again.")

  /// The only request on this socket is H. Its one bounded response ends at EOF.
  @concurrent
  static func read(_ handle: FileHandle, instance: String, before: UInt64?) async throws -> TerminalHistory? {
    let deadline = ContinuousClock.now + .seconds(2)
    var packet = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    repeat {
      try Task.checkCancellation()
      let count = PlatformC.read(handle.fileDescriptor, &buffer, buffer.count)
      if count == 0 {
        if packet.isEmpty, before != nil {
          throw expired
        }
        return try decode(packet, instance: instance, before: before)
      }
      if count > 0 {
        guard packet.count + count <= 65536 else { throw KeeperScreen.Invalid.response }
        packet.append(buffer, count: count)
      } else if errno == EAGAIN {
        try await Task.sleep(for: .milliseconds(5))
      } else if errno != EINTR {
        throw KeeperScreen.Invalid.response
      }
    } while deadline > .now
    throw KeeperScreen.Invalid.response
  }

  static func decode(_ packet: Data, instance: String, before: UInt64?) throws -> TerminalHistory? {
    // Wide-protocol keepers clamp reported width into UInt8 (0 = unspecified, 1...255 columns).
    guard packet.count >= 16, packet[0] == 1, packet[1] == 0x48, packet[3] == 0,
          packet[12 ..< 16].reduce(0, { $0 << 8 | Int($1) }) == packet.count - 16
    else { throw KeeperScreen.Invalid.response }
    let offset = packet[4 ..< 12].reduce(UInt64.zero) { $0 << 8 | UInt64($1) }
    if let before, offset >= before {
      throw KeeperScreen.Invalid.response
    }
    if packet.count == 16, offset == 0 {
      return nil
    }
    guard let text = String(data: packet.dropFirst(16), encoding: .utf8), !text.isEmpty,
          text.unicodeScalars.allSatisfy({ $0.value == 10 || ($0.value >= 32 && !(127 ... 159).contains($0.value)) })
    else { throw KeeperScreen.Invalid.response }
    let page = TerminalHistory(
      text: text, columns: packet[2] == 0 ? nil : Int(packet[2]),
      older: offset == 0 ? nil : TerminalHistoryCursor(instance: instance, offset: offset)
    )
    guard page.isBounded else { throw KeeperScreen.Invalid.response }
    return page
  }
}
