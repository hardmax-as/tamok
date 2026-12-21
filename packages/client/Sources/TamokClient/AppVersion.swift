import Foundation

/// A dotted version number such as 1.0.10, compared number by number: 1.0.10 is newer than 1.0.9, and 1.1 equals 1.1.0.
public nonisolated struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
  /// Without trailing zeros, so equal versions have equal parts.
  private let parts: [Int]
  /// As written, for the UI.
  public let description: String

  /// Nil unless `text` is one to four plain numbers with dots between them.
  public init?(_ text: String) {
    let fields = text.split(separator: ".", omittingEmptySubsequences: false)
    guard (1 ... 4).contains(fields.count) else { return nil }
    var numbers: [Int] = []
    for field in fields {
      guard (1 ... 6).contains(field.utf8.count), field.utf8.allSatisfy({ (0x30 ... 0x39).contains($0) }),
            let number = Int(field)
      else { return nil }
      numbers.append(number)
    }
    while numbers.last == 0 {
      numbers.removeLast()
    }
    parts = numbers
    description = text
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.parts == rhs.parts
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(parts)
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.parts.lexicographicallyPrecedes(rhs.parts)
  }
}

nonisolated extension AppVersion: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let version = try Self(container.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a version number")
    }
    self = version
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }
}
