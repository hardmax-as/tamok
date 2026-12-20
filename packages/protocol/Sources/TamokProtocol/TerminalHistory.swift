import Foundation

/// Exclusive position in a specific keeper process. Later PTY output preserves its meaning.
public struct TerminalHistoryCursor: Codable, Equatable, Sendable {
  public let instance: String
  public let offset: UInt64

  public init(instance: String, offset: UInt64) {
    self.instance = instance
    self.offset = offset
  }

  public var isValid: Bool {
    instance.utf8.count == 64 && offset > 0
  }
}

/// One immutable plain-text capture of retained rows and their contemporaneous screen.
public struct TerminalHistory: Codable, Equatable, Sendable {
  public static let scrollbackRows = 256
  public static let maxRows = scrollbackRows + 300
  public static let maxBytes = 96 * 1024

  public let text: String
  public let columns: Int?

  public let older: TerminalHistoryCursor?

  public init(text: String, columns: Int?, older: TerminalHistoryCursor? = nil) {
    self.older = older
    self.text = text
    self.columns = columns
  }

  public var isBounded: Bool {
    older?.isValid != false && text.utf8.count <= Self.maxBytes && text.utf8.lazy.filter { $0 == 10 }
      .prefix(Self.maxRows).count < Self.maxRows
  }
}
