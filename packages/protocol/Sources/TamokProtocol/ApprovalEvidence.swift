#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

public struct ApprovalEvidence: Codable, Equatable, Hashable, Sendable {
  public static let pageBytes = 32 * 1024
  public static let maxBytes = 16 * 1024 * 1024
  public let byteCount: Int
  public let digest: String

  public init(_ bytes: Data) {
    byteCount = bytes.count
    digest = Self.hash(bytes)
  }

  public static func hash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }

  public func reviewedID(_ permissionID: String) -> String {
    permissionID + "/" + digest
  }
}
