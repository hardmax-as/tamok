import Foundation
import Synchronization
import TamokProtocol

/// The encoded frames waiting for one client's writer, in order and within a byte and frame budget.
///
/// Producers (replies, subscriptions, side streams) never wait. A newer screen, streaming reply, host status
/// or earnings value replaces a queued one with the same key, and a transcript `replace` drops that
/// transcript's queued frames. Every other frame, receipts included, keeps its order. A queue that still
/// exceeds its budget ends the outbox: the connection closes and the client resumes from a snapshot.
final class Outbox: Sendable {
  struct Budget: Equatable, Sendable {
    var bytes: Int
    var frames: Int

    /// Room for a full transcript replace plus screens and receipts; far below what would strain the host.
    static let standard = Budget(bytes: 16 * 1024 * 1024, frames: 4096)
  }

  enum Ending: Equatable, Sendable {
    /// No more frames: the writer still drains what is queued.
    case finished
    /// The client read too slowly: the queue exceeded its budget.
    case overflow
    /// One send waited longer than the writer's limit.
    case stalled
  }

  private struct Entry {
    let text: String
    let bytes: Int
    let key: String?
  }

  private struct State {
    var queue: [Entry] = []
    var head = 0
    var bytes = 0
    var ending: Ending?
    var reader: CheckedContinuation<String?, Never>?
    var endWaiters: [CheckedContinuation<Ending, Never>] = []

    var count: Int {
      queue.count - head
    }

    mutating func popFirst() -> Entry? {
      guard head < queue.count else { return nil }
      let entry = queue[head]
      head += 1
      bytes -= entry.bytes
      if head == queue.count {
        queue.removeAll(keepingCapacity: true)
        head = 0
      } else if head >= 256, head * 2 >= queue.count {
        queue.removeFirst(head)
        head = 0
      }
      return entry
    }

    mutating func removePending(key: String) {
      if head > 0 {
        queue.removeFirst(head)
        head = 0
      }
      queue.removeAll { entry in
        guard entry.key == key else { return false }
        bytes -= entry.bytes
        return true
      }
    }
  }

  let budget: Budget
  private let state = Mutex(State())

  init(budget: Budget = .standard) {
    self.budget = budget
  }

  /// Bytes waiting for the writer.
  var queuedBytes: Int {
    state.withLock(\.bytes)
  }

  var queuedFrames: Int {
    state.withLock(\.count)
  }

  var ending: Ending? {
    state.withLock(\.ending)
  }

  /// Encodes and queues `frame`. Ignored once the outbox has ended.
  /// The initial handshake keeps its position even when fresh values arrive before the writer drains it.
  func yield(_ frame: ServerFrame, coalesce: Bool = true) {
    guard let text = ClientConnection.encode(frame) else { return }
    let coalescing = coalesce ? Self.coalescing(frame) : nil
    let entry = Entry(text: text, bytes: text.utf8.count, key: coalescing?.key)
    var reader: CheckedContinuation<String?, Never>?
    var overflowed: (CheckedContinuation<String?, Never>?, [CheckedContinuation<Ending, Never>])?
    state.withLock { state in
      guard state.ending == nil else { return }
      if entry.bytes > budget.bytes {
        overflowed = Self.end(&state, .overflow)
        return
      }
      if let waiting = state.reader {
        state.reader = nil
        reader = waiting
        return
      }
      if let coalescing, coalescing.supersedes {
        state.removePending(key: coalescing.key)
      }
      state.queue.append(entry)
      state.bytes += entry.bytes
      if state.bytes > budget.bytes || state.count > budget.frames {
        overflowed = Self.end(&state, .overflow)
      }
    }
    reader?.resume(returning: text)
    if let (reader, waiters) = overflowed {
      Self.resume(reader, waiters, .overflow)
    }
  }

  /// The next frame for the writer, or nil once the outbox has ended or the writer task is cancelled.
  func next() async -> String? {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let ready: String?? = state.withLock { state in
          if let entry = state.popFirst() {
            return .some(entry.text)
          }
          if state.ending != nil || Task.isCancelled {
            return .some(nil)
          }
          state.reader = continuation
          return .none
        }
        if let ready {
          continuation.resume(returning: ready)
        }
      }
    } onCancel: {
      let reader = state.withLock { state in
        defer { state.reader = nil }
        return state.reader
      }
      reader?.resume(returning: nil)
    }
  }

  /// Ends the outbox. `.overflow` and `.stalled` drop what is queued. The first ending wins.
  func end(_ ending: Ending) {
    // Empty unless this call set the ending.
    let (reader, waiters) = state.withLock { Self.end(&$0, ending) }
    Self.resume(reader, waiters, ending)
  }

  func finish() {
    end(.finished)
  }

  /// Returns once the outbox has ended, with the reason.
  func ended() async -> Ending {
    await withCheckedContinuation { continuation in
      let ending: Ending? = state.withLock { state in
        if let ending = state.ending {
          return ending
        }
        state.endWaiters.append(continuation)
        return nil
      }
      if let ending {
        continuation.resume(returning: ending)
      }
    }
  }

  private static func end(_ state: inout State, _ ending: Ending)
    -> (CheckedContinuation<String?, Never>?, [CheckedContinuation<Ending, Never>])
  {
    guard state.ending == nil else { return (nil, []) }
    state.ending = ending
    if ending != .finished {
      state.queue.removeAll()
      state.head = 0
      state.bytes = 0
    }
    let reader = state.reader
    let waiters = state.endWaiters
    state.reader = nil
    state.endWaiters.removeAll()
    return (reader, waiters)
  }

  private static func resume(
    _ reader: CheckedContinuation<String?, Never>?, _ waiters: [CheckedContinuation<Ending, Never>], _ ending: Ending
  ) {
    reader?.resume(returning: nil)
    waiters.forEach { $0.resume(returning: ending) }
  }

  /// Frames a newer one makes obsolete. `supersedes` drops the queued frames with the same key.
  static func coalescing(_ frame: ServerFrame) -> (key: String, supersedes: Bool)? {
    switch frame {
    case let .screen(snapshot): ("screen\u{0}" + snapshot.sessionId, true)
    case let .streamingText(text): ("streaming\u{0}" + text.sessionId, true)
    case let .transcript(sessionId, _, replace): ("transcript\u{0}" + sessionId, replace)
    case .hostStatus: ("hostStatus", true)
    case .sessionResources: ("sessionResources", true)
    case .earnings, .earningsUnsupported: ("earnings", true)
    default: nil
    }
  }
}

extension ClientConnection {
  /// Drains `outbox` in order. A send that waits longer than `stallLimit` ends the outbox as stalled, which
  /// closes the connection (HostServer.runClient).
  static func writeFrames(
    _ outbox: Outbox, devices: DeviceStore, deviceId: String, stallLimit: Duration = sendStallLimit,
    clock: any Clock<Duration> = .continuous,
    send: @escaping @Sendable (String) async throws -> Void
  ) async {
    while let text = await outbox.next() {
      // Check before each send. Buffered read replies and unsolicited updates lose access together.
      guard !Task.isCancelled, await devices.contains(id: deviceId) else { return }
      switch await sendWithin(stallLimit, clock: clock, text, send) {
      case .sent: continue
      case .failed: return
      case .stalled:
        outbox.end(.stalled)
        return
      }
    }
  }

  enum SendOutcome: Sendable {
    case sent, failed, stalled
  }

  /// One send raced against a deadline. The transport's writer stops waiting when its task is cancelled.
  private static func sendWithin(
    _ limit: Duration, clock: any Clock<Duration>, _ text: String,
    _ send: @escaping @Sendable (String) async throws -> Void
  ) async -> SendOutcome {
    await withTaskGroup(of: SendOutcome.self) { group in
      group.addTask {
        do {
          try await send(text)
          return .sent
        } catch {
          return .failed
        }
      }
      group.addTask {
        do { try await clock.sleep(for: limit) } catch { return .failed }
        return .stalled
      }
      let first = await group.next() ?? .failed
      group.cancelAll()
      return first
    }
  }
}
