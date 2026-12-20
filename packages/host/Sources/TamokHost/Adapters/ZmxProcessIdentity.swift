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

/// A live child keeps its selection across host restarts. A reused PID has a new kernel birth time.
enum ZmxProcessIdentity {
  private static let boot: String? = PlatformProcess.bootSessionID()

  static func instance(_ entry: ZmxSessionEntry) -> UUID? {
    guard let boot, let child = KernelProcess.facts(entry.pid) else { return nil }
    return identifier(entry, boot: boot, seconds: child.startSeconds, micros: child.startMicros)
  }

  static func identifier(_ entry: ZmxSessionEntry, boot: String, seconds: UInt64, micros: UInt64) -> UUID? {
    guard let created = entry.created.flatMap({ UInt64(exactly: $0.timeIntervalSince1970) }) else { return nil }
    let identity = "\(boot):\(entry.pid):\(created):\(seconds):\(micros):\(entry.name)"
    let hash = SHA256.hash(data: Data(identity.utf8))
    return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }
}
