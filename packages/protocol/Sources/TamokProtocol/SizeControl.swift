import Foundation

/// A claim number increases for each tap on this connection. It is never saved with the reader layout.
public struct SizeOwner: Codable, Equatable, Sendable {
  public let epoch: UUID
  public let pane: UUID
  public let claim: UInt64

  public init(epoch: UUID, pane: UUID, claim: UInt64) {
    self.epoch = epoch
    self.pane = pane
    self.claim = claim
  }
}

public enum SizeAction: Codable, Equatable, Sendable {
  case take
  case resize(columns: Int, rows: Int)
  case release
}
