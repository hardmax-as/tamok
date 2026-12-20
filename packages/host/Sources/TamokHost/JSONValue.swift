import Foundation

/// A Sendable JSON tree for payloads whose shape the host does not own (hook `tool_input`).
/// Keeps unknown fields intact so they can be echoed back (`updatedInput` must repeat the whole input).
public enum JSONValue: Codable, Equatable, Hashable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = try .object(container.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case let .bool(value): try container.encode(value)
    case let .number(value): try container.encode(value)
    case let .string(value): try container.encode(value)
    case let .array(value): try container.encode(value)
    case let .object(value): try container.encode(value)
    }
  }

  public subscript(key: String) -> JSONValue? {
    if case let .object(object) = self {
      return object[key]
    }
    return nil
  }

  public var stringValue: String? {
    if case let .string(value) = self {
      return value
    }
    return nil
  }

  public var arrayValue: [JSONValue]? {
    if case let .array(value) = self {
      return value
    }
    return nil
  }

  public var boolValue: Bool? {
    if case let .bool(value) = self {
      return value
    }
    return nil
  }

  /// Compact JSON with sorted keys, for showing an unknown tool input as text.
  public var compactText: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(self) else { return "" }
    return String(bytes: data, encoding: .utf8) ?? ""
  }
}
