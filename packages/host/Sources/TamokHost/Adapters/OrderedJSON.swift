import Foundation

/// A JSON value that keeps key order and the exact text of strings and numbers, so a settings file
/// can be edited without rewriting what Tamok did not touch. Serialised in `JSON.stringify(v, null, 2)`
/// style, which is how Claude Code and Codex write their files: a file already in that style
/// round-trips byte for byte.
indirect enum OrderedJSON: Equatable {
  struct Member: Equatable {
    var key: String
    var rawKey: String
    var value: OrderedJSON
  }

  case object([Member])
  case array([OrderedJSON])
  /// The literal including quotes and escapes, as found in the file.
  case string(raw: String)
  case number(raw: String)
  case bool(Bool)
  case null

  enum ParseError: Error, Equatable {
    case invalid(offset: Int)
    case tooDeep
  }

  // MARK: Building

  static func string(_ value: String) -> OrderedJSON {
    .string(raw: encodeString(value))
  }

  static func number(_ value: Int) -> OrderedJSON {
    .number(raw: String(value))
  }

  static func fields(_ pairs: [(String, OrderedJSON)]) -> OrderedJSON {
    .object(pairs.map { Member(key: $0.0, rawKey: encodeString($0.0), value: $0.1) })
  }

  static func encodeString(_ value: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let data = (try? encoder.encode(value)) ?? Data("\"\"".utf8)
    return String(bytes: data, encoding: .utf8) ?? "\"\""
  }

  // MARK: Reading

  var stringValue: String? {
    guard case let .string(raw) = self else { return nil }
    return try? JSONDecoder().decode(String.self, from: Data(raw.utf8))
  }

  var members: [Member]? {
    guard case let .object(members) = self else { return nil }
    return members
  }

  var elements: [OrderedJSON]? {
    guard case let .array(elements) = self else { return nil }
    return elements
  }

  subscript(key: String) -> OrderedJSON? {
    members?.last { $0.key == key }?.value
  }

  /// Sets `key`, replacing the value in place when present, else appending at the end.
  mutating func set(_ key: String, _ value: OrderedJSON) {
    guard case var .object(members) = self else { return }
    if let index = members.lastIndex(where: { $0.key == key }) {
      members[index].value = value
    } else {
      members.append(Member(key: key, rawKey: OrderedJSON.encodeString(key), value: value))
    }
    self = .object(members)
  }

  mutating func remove(_ key: String) {
    guard case let .object(members) = self else { return }
    self = .object(members.filter { $0.key != key })
  }

  // MARK: Parse

  static func parse(_ data: Data) throws -> OrderedJSON {
    var parser = Parser(bytes: Array(data))
    parser.skipWhitespace()
    let value = try parser.value(depth: 0)
    parser.skipWhitespace()
    guard parser.index == parser.bytes.count else { throw ParseError.invalid(offset: parser.index) }
    return value
  }

  private struct Parser {
    let bytes: [UInt8]
    var index = 0

    mutating func skipWhitespace() {
      while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) {
        index += 1
      }
    }

    mutating func value(depth: Int) throws -> OrderedJSON {
      guard depth < 64 else { throw ParseError.tooDeep }
      guard index < bytes.count else { throw ParseError.invalid(offset: index) }
      switch bytes[index] {
      case UInt8(ascii: "{"): return try object(depth: depth)
      case UInt8(ascii: "["): return try array(depth: depth)
      case UInt8(ascii: "\""): return try .string(raw: stringLiteral())
      case UInt8(ascii: "t"): return try literal("true", .bool(true))
      case UInt8(ascii: "f"): return try literal("false", .bool(false))
      case UInt8(ascii: "n"): return try literal("null", .null)
      default: return try number()
      }
    }

    mutating func object(depth: Int) throws -> OrderedJSON {
      index += 1
      var members: [Member] = []
      skipWhitespace()
      if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
        index += 1
        return .object(members)
      }
      while true {
        skipWhitespace()
        let rawKey = try stringLiteral()
        let key = (try? JSONDecoder().decode(String.self, from: Data(rawKey.utf8))) ?? rawKey
        skipWhitespace()
        try expect(":")
        skipWhitespace()
        try members.append(Member(key: key, rawKey: rawKey, value: value(depth: depth + 1)))
        skipWhitespace()
        if try separatorEnds("}") {
          return .object(members)
        }
      }
    }

    mutating func array(depth: Int) throws -> OrderedJSON {
      index += 1
      var elements: [OrderedJSON] = []
      skipWhitespace()
      if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
        index += 1
        return .array(elements)
      }
      while true {
        skipWhitespace()
        try elements.append(value(depth: depth + 1))
        skipWhitespace()
        if try separatorEnds("]") {
          return .array(elements)
        }
      }
    }

    /// Consumes `,` (returns false) or the closing character (returns true).
    mutating func separatorEnds(_ close: Character) throws -> Bool {
      guard index < bytes.count else { throw ParseError.invalid(offset: index) }
      if bytes[index] == UInt8(ascii: ",") {
        index += 1
        return false
      }
      try expect(close)
      return true
    }

    mutating func expect(_ character: Character) throws {
      guard index < bytes.count, let ascii = character.asciiValue, bytes[index] == ascii else {
        throw ParseError.invalid(offset: index)
      }
      index += 1
    }

    mutating func stringLiteral() throws -> String {
      guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw ParseError.invalid(offset: index) }
      let start = index
      index += 1
      while index < bytes.count {
        switch bytes[index] {
        case UInt8(ascii: "\\"): index += 2
        case UInt8(ascii: "\""):
          index += 1
          guard let text = String(bytes: bytes[start ..< index], encoding: .utf8) else {
            throw ParseError.invalid(offset: start)
          }
          return text
        case 0x00 ..< 0x20: throw ParseError.invalid(offset: index)
        default: index += 1
        }
      }
      throw ParseError.invalid(offset: start)
    }

    mutating func literal(_ word: String, _ value: OrderedJSON) throws -> OrderedJSON {
      let wordBytes = Array(word.utf8)
      guard index + wordBytes.count <= bytes.count, Array(bytes[index ..< index + wordBytes.count]) == wordBytes else {
        throw ParseError.invalid(offset: index)
      }
      index += wordBytes.count
      return value
    }

    mutating func number() throws -> OrderedJSON {
      let start = index
      let allowed = Set("+-0123456789.eE".utf8)
      while index < bytes.count, allowed.contains(bytes[index]) {
        index += 1
      }
      guard index > start, let raw = String(bytes: bytes[start ..< index], encoding: .utf8),
            Double(raw) != nil
      else { throw ParseError.invalid(offset: start) }
      return .number(raw: raw)
    }
  }

  // MARK: Serialise

  /// `JSON.stringify(value, null, 2)` layout.
  func serialized(indent: Int = 0) -> String {
    let pad = String(repeating: " ", count: indent)
    let inner = String(repeating: " ", count: indent + 2)
    switch self {
    case let .object(members):
      if members.isEmpty {
        return "{}"
      }
      let body = members.map { "\(inner)\($0.rawKey): \($0.value.serialized(indent: indent + 2))" }
      return "{\n" + body.joined(separator: ",\n") + "\n\(pad)}"
    case let .array(elements):
      if elements.isEmpty {
        return "[]"
      }
      let body = elements.map { inner + $0.serialized(indent: indent + 2) }
      return "[\n" + body.joined(separator: ",\n") + "\n\(pad)]"
    case let .string(raw), let .number(raw):
      return raw
    case let .bool(value):
      return value ? "true" : "false"
    case .null:
      return "null"
    }
  }
}
