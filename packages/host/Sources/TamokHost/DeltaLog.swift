import Foundation
import TamokProtocol

/// Bounded ring buffer of session deltas, for resuming a client from `hello.lastSeq`.
///
/// Sequence numbers start at the host's start time in milliseconds, not at 0. A host restart therefore
/// begins above every seq the previous process handed out, so a client's old `lastSeq` falls outside the
/// buffer and gets a snapshot instead of a wrong replay. (The protocol has no epoch field; this keeps
/// v1 unchanged.)
public struct DeltaLog: Sendable {
  public let capacity: Int
  /// The latest seq handed out. Frames are buffered for seqs in `(baseSeq, currentSeq]`.
  public private(set) var currentSeq: UInt64
  private var frames: [ServerFrame] = []
  private var head = 0

  public init(capacity: Int = 1024, startSeq: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) {
    self.capacity = max(1, capacity)
    currentSeq = startSeq
  }

  /// The oldest seq a client can resume from: everything after it is still buffered.
  public var baseSeq: UInt64 {
    currentSeq - UInt64(frames.count)
  }

  public mutating func nextSeq() -> UInt64 {
    currentSeq += 1
    return currentSeq
  }

  /// Buffers a frame that carries the seq just returned by `nextSeq()`.
  public mutating func append(_ frame: ServerFrame) {
    if frames.count < capacity {
      frames.append(frame)
    } else {
      frames[head] = frame
      head = (head + 1) % capacity
    }
  }

  /// The frames after `lastSeq`, oldest first, or nil when they are no longer (or never were) buffered.
  public func frames(after lastSeq: UInt64) -> [ServerFrame]? {
    guard lastSeq >= baseSeq, lastSeq <= currentSeq else { return nil }
    let ordered = Array(frames[head...] + frames[..<head])
    return Array(ordered.suffix(Int(currentSeq - lastSeq)))
  }
}
