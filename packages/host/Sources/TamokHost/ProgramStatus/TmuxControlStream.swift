import Foundation

/// Reads tmux control-mode output (`tmux -C`): `%output %<pane> <data>` lines (and `%extended-output %<pane>
/// <age> : <data>` when flow control is on), where tmux writes bytes below a space and `\` as three-digit octal
/// escapes and everything else raw (tmux 3.8 `control.c`, verified against a real server). Each pane's
/// bytes go through its own `OSC7501Scanner` into its own records.
///
/// Untrusted input with caps: a line longer than `maxLineBytes` is skipped without being buffered, and at most
/// `maxPanes` panes keep records (the least recently active pane is dropped).
public struct TmuxControlStream: Sendable {
  public static let maxLineBytes = 1024 * 1024
  public static let maxPanes = 512

  public struct Output: Equatable, Sendable {
    public var pane: String
    public var bytes: [UInt8]
  }

  private struct Pane {
    var scanner = OSC7501Scanner()
    var records = ProgramStatusRecords()
    var lastSeen: UInt64 = 0
  }

  private var line: [UInt8] = []
  private var skippingLine = false
  private var panes: [String: Pane] = [:]
  private var counter: UInt64 = 0

  public init() {}

  public var bufferedBytes: Int {
    line.count
  }

  public var paneCount: Int {
    panes.count
  }

  /// Feeds a chunk of control-mode output; returns the events found per pane.
  @discardableResult
  public mutating func feed(_ data: Data, at time: Date) -> [String: [ProgramStatusEvent]] {
    var events: [String: [ProgramStatusEvent]] = [:]
    for byte in data {
      if byte == UInt8(ascii: "\n") {
        if !skippingLine {
          handle(line, at: time, into: &events)
        }
        line.removeAll(keepingCapacity: true)
        skippingLine = false
      } else if !skippingLine {
        if line.count >= Self.maxLineBytes {
          line.removeAll()
          skippingLine = true
        } else {
          line.append(byte)
        }
      }
    }
    return events
  }

  public func summary(pane: String) -> ProgramStatusSummary? {
    panes[pane]?.records.summary
  }

  /// Drops panes that no longer exist, so their records cannot outlive them.
  public mutating func keepOnly(panes keep: Set<String>) {
    panes = panes.filter { keep.contains($0.key) }
  }

  private mutating func handle(_ bytes: [UInt8], at time: Date, into events: inout [String: [ProgramStatusEvent]]) {
    // Raw bytes that are not UTF-8 cannot be part of a 7501 report (which is ASCII), so lossy is fine.
    var text = String(bytes: bytes, encoding: .utf8) ?? lossyUTF8(Data(bytes))
    if text.last == "\r" {
      text.removeLast()
    }
    guard let output = Self.decodeOutput(text[...]) else { return }
    var pane = panes[output.pane] ?? Pane()
    let found = pane.scanner.feed(output.bytes)
    for event in found {
      pane.records.apply(event, at: time)
    }
    counter += 1
    pane.lastSeen = counter
    panes[output.pane] = pane
    if panes.count > Self.maxPanes, let oldest = panes.min(by: { $0.value.lastSeen < $1.value.lastSeen }) {
      panes.removeValue(forKey: oldest.key)
    }
    if !found.isEmpty {
      events[output.pane, default: []] += found
    }
  }

  /// One `%output` or `%extended-output` line, unescaped. Nil for every other notification.
  public static func decodeOutput(_ line: Substring) -> Output? {
    let data: Substring
    let pane: Substring
    if line.hasPrefix("%output ") {
      let rest = line.dropFirst("%output ".count)
      guard let space = rest.firstIndex(of: " ") else { return nil }
      pane = rest[..<space]
      data = rest[rest.index(after: space)...]
    } else if line.hasPrefix("%extended-output ") {
      let rest = line.dropFirst("%extended-output ".count)
      guard let space = rest.firstIndex(of: " "), let colon = rest.range(of: " : ") else { return nil }
      pane = rest[..<space]
      data = rest[colon.upperBound...]
    } else {
      return nil
    }
    guard TmuxParsers.isPaneID(String(pane)) else { return nil }
    return Output(pane: String(pane), bytes: unescape(data))
  }

  /// `\ooo` → the byte; everything else is copied as UTF-8.
  static func unescape(_ text: Substring) -> [UInt8] {
    let source = Array(text.utf8)
    var bytes: [UInt8] = []
    bytes.reserveCapacity(source.count)
    var index = 0
    while index < source.count {
      let byte = source[index]
      if byte == UInt8(ascii: "\\"), index + 4 <= source.count, let value = octal(source[(index + 1) ..< (index + 4)]) {
        bytes.append(value)
        index += 4
      } else {
        bytes.append(byte)
        index += 1
      }
    }
    return bytes
  }

  private static func octal(_ digits: ArraySlice<UInt8>) -> UInt8? {
    guard digits.count == 3 else { return nil }
    var value = 0
    for digit in digits {
      guard digit >= UInt8(ascii: "0"), digit <= UInt8(ascii: "7") else { return nil }
      value = value * 8 + Int(digit - UInt8(ascii: "0"))
    }
    return value <= 0xFF ? UInt8(value) : nil
  }
}
