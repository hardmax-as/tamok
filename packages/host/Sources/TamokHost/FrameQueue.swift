import TamokProtocol

/// The client frames a connection has read and not yet handled, in the order they arrived (`ClientConnection.pump`).
///
/// Bounded: once `capacity` frames wait, `push` waits too, so a client that sends faster than its requests are handled
/// slows the reading of its own socket instead of growing the host's memory.
actor FrameQueue {
  static let capacity = 32

  private var frames: [ClientFrame] = []
  private var consumer: CheckedContinuation<ClientFrame?, Never>?
  private var producers: [CheckedContinuation<Void, Never>] = []
  private var finished = false

  /// Appends `frame`, waiting while the queue is full. Frames pushed after `finish()` are dropped.
  func push(_ frame: ClientFrame) async {
    while frames.count >= Self.capacity, !finished {
      await withCheckedContinuation { producers.append($0) }
    }
    guard !finished else { return }
    if let consumer {
      self.consumer = nil
      consumer.resume(returning: frame)
    } else {
      frames.append(frame)
    }
  }

  /// The oldest frame, waiting for one; nil once the queue is finished and empty.
  func next() async -> ClientFrame? {
    if !frames.isEmpty {
      let frame = frames.removeFirst()
      if !producers.isEmpty {
        producers.removeFirst().resume()
      }
      return frame
    }
    if finished {
      return nil
    }
    return await withCheckedContinuation { consumer = $0 }
  }

  /// No more frames will come: the consumer gets the ones already queued, then nil.
  func finish() {
    finished = true
    consumer?.resume(returning: nil)
    consumer = nil
    producers.forEach { $0.resume() }
    producers.removeAll()
  }
}
