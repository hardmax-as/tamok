import Foundation
import TamokProtocol

/// One OSC 7501 Program Status report (`ESC ] 7501 ; pairs ST`), validated against revision 0.4 of the
/// protocol (docs/versions/2026-11-28-osc7501-program-status.md). Written from the spec's prose, not copied
/// from any implementation.
///
/// The bytes come from a terminal stream, so they are untrusted (docs/CLAUDE.md, non-negotiable 3): every
/// limit is a hard cap, a report that breaks one is dropped whole, and decoded text with a control character
/// is refused. Nothing from a report is ever executed, fetched or logged.
public struct ProgramStatusReport: Equatable, Sendable {
  public typealias State = ProgramStatusState
  public typealias Kind = ProgramStatusState.Kind

  public var state: State
  /// The record path ("build/test"); empty for the root record.
  public var id: String
  public var kind: Kind?
  public var progress: Int?
  public var app: String?
  public var title: String?
  public var msg: String?

  // Limits from the spec's table, in bytes.
  static let maxKeyBytes = 16
  static let maxAppBytes = 32
  static let maxMsgEncoded = 2732
  static let maxMsgDecoded = 2048
  static let maxTitleEncoded = 256
  static let maxTitleDecoded = 192
  static let maxIDBytes = 128
  static let maxIDSegmentBytes = 32
  static let maxIDDepth = 8

  /// Parses the payload after `7501;`. Nil when the report must be ignored: no recognised `state`, a bad
  /// `id`, a broken limit, invalid base64 or UTF-8, or a control character in decoded text.
  public static func parse(_ payload: some StringProtocol) -> ProgramStatusReport? {
    guard let fields = pairs(payload), let state = fields["state"].flatMap(State.init(rawValue:)) else {
      return nil
    }
    return try? ProgramStatusReport(state: state, fields: fields)
  }

  private struct Discard: Error {}

  private init(state: State, fields: [String: String]) throws {
    self.state = state
    id = ""
    if let id = fields["id"] {
      guard Self.isValidID(id) else { throw Discard() }
      self.id = id
    }
    if state == .blocked {
      kind = fields["kind"].flatMap(Kind.init(rawValue:))
    }
    if state == .working || state == .blocked {
      progress = fields["progress"].flatMap(Self.percent)
    }
    if let app = fields["app"] {
      guard app.utf8.count <= Self.maxAppBytes else { throw Discard() }
      self.app = app.wholeMatch(of: /[A-Za-z0-9_.+\-]{1,32}/) == nil ? nil : app
    }
    title = try fields["title"].map { try Self.decodeText(
      $0,
      maxEncoded: Self.maxTitleEncoded,
      maxDecoded: Self.maxTitleDecoded
    ) }
    msg = try fields["msg"]
      .map { try Self.decodeText($0, maxEncoded: Self.maxMsgEncoded, maxDecoded: Self.maxMsgDecoded) }
  }

  init(state: State, id: String) {
    self.state = state
    self.id = id
  }

  /// `key=value` pairs split on `:`; malformed pairs are skipped, the last of a repeated key wins. Nil when a
  /// key is over its limit (the whole report is then dropped).
  private static func pairs(_ payload: some StringProtocol) -> [String: String]? {
    var fields: [String: String] = [:]
    for rawPair in payload.split(separator: ":", omittingEmptySubsequences: false) {
      guard let equals = rawPair.firstIndex(of: "=") else { continue }
      let key = rawPair[..<equals].trimmingCharacters(in: .whitespaces)
      let value = rawPair[rawPair.index(after: equals)...].trimmingCharacters(in: .whitespaces)
      guard !key.isEmpty, key.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) else { continue }
      guard key.utf8.count <= maxKeyBytes else { return nil }
      guard value.utf8.allSatisfy(isValueByte) else { continue }
      fields[key] = value
    }
    return fields
  }

  private static func percent(_ text: String) -> Int? {
    guard !text.isEmpty, text.utf8.count <= 3, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
          let value = Int(text), value <= 100
    else { return nil }
    return value
  }

  /// `msg` for display outside a terminal grid: invisible formatting (bidi overrides, zero-width
  /// characters) removed, so a report cannot disguise what it says. Nil when nothing visible is left.
  public var displayMessage: String? {
    msg.flatMap(Self.disarm)
  }

  public var displayTitle: String? {
    title.flatMap(Self.disarm)
  }

  static func disarm(_ text: String) -> String? {
    var scalars = String.UnicodeScalarView()
    for scalar in text.unicodeScalars where scalar.properties.generalCategory != .format {
      scalars.append(scalar)
    }
    let clean = String(scalars).trimmingCharacters(in: .whitespaces)
    return clean.isEmpty ? nil : clean
  }

  /// `[A-Za-z0-9_.,+/=-]`: the spec's value set (no `:` or `;`, so no escaping is ever needed).
  private static func isValueByte(_ byte: UInt8) -> Bool {
    switch byte {
    case 0x30 ... 0x39, 0x41 ... 0x5A, 0x61 ... 0x7A: true
    case UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: ","), UInt8(ascii: "+"), UInt8(ascii: "/"),
         UInt8(ascii: "="), UInt8(ascii: "-"): true
    default: false
    }
  }

  private static func isValidID(_ id: String) -> Bool {
    guard id.utf8.count <= maxIDBytes else { return false }
    let segments = id.split(separator: "/", omittingEmptySubsequences: false)
    guard segments.count <= maxIDDepth else { return false }
    return segments.allSatisfy { $0.wholeMatch(of: /[A-Za-z0-9_.+\-]{1,32}/) != nil }
  }

  /// Standard base64 of UTF-8, padding optional. The encoded size is checked before decoding.
  private static func decodeText(_ encoded: String, maxEncoded: Int, maxDecoded: Int) throws -> String {
    guard encoded.utf8.count <= maxEncoded else { throw Discard() }
    var padded = encoded
    switch padded.utf8.count % 4 {
    case 2: padded += "=="
    case 3: padded += "="
    case 1: throw Discard()
    default: break
    }
    guard let data = Data(base64Encoded: padded), data.count <= maxDecoded,
          let text = String(data: data, encoding: .utf8)
    else { throw Discard() }
    // Control characters (C0, DEL, C1) are refused, newline and tab included.
    guard !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
      throw Discard()
    }
    return text
  }
}
