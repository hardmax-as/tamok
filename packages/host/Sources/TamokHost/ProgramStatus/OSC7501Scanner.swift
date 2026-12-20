import Foundation

/// What the scanner found in a terminal byte stream that matters for program status records.
public enum ProgramStatusEvent: Equatable, Sendable {
  case report(ProgramStatusReport)
  /// OSC 133 `A`: a new shell prompt began, so `working` and `blocked` records end.
  case promptStart
  /// `RIS` (`ESC c`): a full reset removes every record.
  case reset

  public var report: ProgramStatusReport? {
    if case let .report(report) = self {
      return report
    }
    return nil
  }
}

/// Finds OSC 7501 reports (and the prompt and reset events that end records) in a raw VT byte stream that
/// arrives in arbitrary chunks. A sequence split across reads is joined; any OSC longer than
/// `maxSequenceBytes` is skipped without being buffered, so a huge clipboard or image OSC costs nothing.
///
/// Terminators are BEL or `ESC \`. An `ESC` that does not start `ESC \`, or a CAN/SUB, aborts the OSC (as a
/// terminal parser does). 8-bit C1 controls are not recognised: the streams are UTF-8, where those bytes are
/// continuation bytes.
public struct OSC7501Scanner: Sendable {
  /// The spec's cap for a whole sequence, OSC through ST.
  public static let maxSequenceBytes = 4096

  private enum Mode {
    case ground
    case escape
    case osc
    /// Inside an OSC, after an `ESC`: `\` ends it, anything else aborts it.
    case oscEscape
  }

  private var mode: Mode = .ground
  private var buffer: [UInt8] = []
  private var overflow = false

  public init() {}

  /// Bytes held for an unfinished OSC (at most `maxSequenceBytes`).
  public var bufferedBytes: Int {
    buffer.count
  }

  public mutating func feed(_ data: Data) -> [ProgramStatusEvent] {
    feed(Array(data))
  }

  public mutating func feed(_ bytes: some Sequence<UInt8>) -> [ProgramStatusEvent] {
    var events: [ProgramStatusEvent] = []
    for byte in bytes {
      step(byte, into: &events)
    }
    return events
  }

  private mutating func step(_ byte: UInt8, into events: inout [ProgramStatusEvent]) {
    switch mode {
    case .ground:
      if byte == 0x1B {
        mode = .escape
      }
    case .escape:
      escape(byte, into: &events)
    case .osc:
      switch byte {
      case 0x07:
        finish(terminatorBytes: 1, into: &events)
      case 0x1B:
        mode = .oscEscape
      case 0x18, 0x1A:
        abort()
      default:
        collect(byte)
      }
    case .oscEscape:
      if byte == UInt8(ascii: "\\") {
        finish(terminatorBytes: 2, into: &events)
      } else {
        abort()
        mode = .escape
        escape(byte, into: &events)
      }
    }
  }

  private mutating func escape(_ byte: UInt8, into events: inout [ProgramStatusEvent]) {
    switch byte {
    case UInt8(ascii: "]"):
      mode = .osc
      buffer.removeAll(keepingCapacity: true)
      overflow = false
    case UInt8(ascii: "c"):
      events.append(.reset)
      mode = .ground
    case 0x1B:
      mode = .escape
    default:
      mode = .ground
    }
  }

  private mutating func collect(_ byte: UInt8) {
    guard !overflow else { return }
    // ESC ] + payload + the shortest terminator must fit the cap.
    if buffer.count + 1 > Self.maxSequenceBytes - 3 {
      overflow = true
      buffer.removeAll()
      return
    }
    buffer.append(byte)
  }

  private mutating func abort() {
    buffer.removeAll(keepingCapacity: true)
    overflow = false
    mode = .ground
  }

  private mutating func finish(terminatorBytes: Int, into events: inout [ProgramStatusEvent]) {
    defer { abort() }
    guard !overflow, 2 + buffer.count + terminatorBytes <= Self.maxSequenceBytes else { return }
    if buffer.starts(with: Self.prefix7501) {
      let payload = buffer.dropFirst(Self.prefix7501.count)
      // `?` alone is the program's feature probe, not a report.
      guard payload.elementsEqual([UInt8(ascii: "?")]) == false,
            let text = String(bytes: payload, encoding: .utf8),
            let report = ProgramStatusReport.parse(text)
      else { return }
      events.append(.report(report))
    } else if buffer.elementsEqual(Self.prompt133) || buffer.starts(with: Self.prompt133 + [UInt8(ascii: ";")]) {
      events.append(.promptStart)
    }
  }

  private static let prefix7501 = Array("7501;".utf8)
  private static let prompt133 = Array("133;A".utf8)
}
