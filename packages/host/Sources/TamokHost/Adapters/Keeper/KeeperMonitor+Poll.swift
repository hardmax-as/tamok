#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
import TamokProtocol

extension KeeperMonitor {
  struct PollBatch: Sendable {
    let ids: [String]
    let handles: [FileHandle]
    let fds: [pollfd]
  }

  mutating func preparePoll() -> PollBatch {
    if ContinuousClock.now >= nextScan {
      scan()
    }
    var ids: [String] = []
    var handles: [FileHandle] = []
    var fds: [pollfd] = []
    ids.reserveCapacity(watches.count)
    handles.reserveCapacity(watches.count)
    fds.reserveCapacity(watches.count)
    for id in watches.keys.sorted() {
      guard let watch = watches[id] else { continue }
      ids.append(id)
      handles.append(watch.handle)
      fds.append(pollfd(fd: watch.handle.fileDescriptor, events: Int16(POLLIN), revents: 0))
    }
    return PollBatch(ids: ids, handles: handles, fds: fds)
  }

  static func waitForPoll(
    _ batch: PollBatch,
    timeoutMilliseconds: Int32 = 250,
    isolation: isolated (any Actor)? = #isolation
  ) async -> [pollfd] {
    var fds = batch.fds
    guard !Task.isCancelled else { return fds }
    if !fds.isEmpty {
      let immediate = withExtendedLifetime(batch.handles) {
        poll(&fds, nfds_t(fds.count), 0)
      }
      if immediate != 0 {
        return fds
      }
    }
    #if canImport(Darwin)
      await waitForReadability(
        batch.handles,
        timeoutMilliseconds: timeoutMilliseconds,
        isolation: isolation
      )
    #else
      let timeout = Duration.milliseconds(Int(timeoutMilliseconds))
      if fds.isEmpty {
        try? await Task.sleep(for: timeout)
        return fds
      }
      let deadline = ContinuousClock.now + timeout
      while !Task.isCancelled {
        let ready = withExtendedLifetime(batch.handles) {
          poll(&fds, nfds_t(fds.count), 0)
        }
        if ready != 0 || ContinuousClock.now >= deadline {
          return fds
        }
        let remaining = deadline - ContinuousClock.now
        try? await Task.sleep(for: min(remaining, .milliseconds(10)))
      }
    #endif
    if !fds.isEmpty {
      withExtendedLifetime(batch.handles) {
        _ = poll(&fds, nfds_t(fds.count), 0)
      }
    }
    return fds
  }

  #if canImport(Darwin)
    /// Single non-blocking serial queue for kqueue `DispatchSource` event/cancel callbacks.
    /// Callbacks only flip state, cancel sources and resume continuations (never block).
    private static let kqueueQueue = DispatchQueue(label: "tamok.keeper.kqueue", qos: .userInitiated)

    /// Waits for any watched descriptor to become readable (or reach EOF/HUP) using kqueue-backed
    /// read and timer `DispatchSource`s so status polling blocks zero OS threads and never hops
    /// onto Swift's cooperative thread pool.
    private static func waitForReadability(
      _ handles: [FileHandle],
      timeoutMilliseconds: Int32,
      isolation _: isolated (any Actor)? = #isolation
    ) async {
      let waiter = ReadWaitGroup()
      defer {
        withExtendedLifetime(waiter) {}
        withExtendedLifetime(handles) {}
      }
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          waiter.start(
            handles: handles,
            timeoutMilliseconds: timeoutMilliseconds,
            queue: kqueueQueue,
            continuation: continuation
          )
        }
      } onCancel: {
        waiter.cancelAll()
      }
    }
  #endif

  mutating func finishPoll(_ batch: PollBatch, ready: [pollfd]) -> [SessionSummary] {
    for ((id, handle), fd) in zip(zip(batch.ids, batch.handles), ready) {
      guard watches[id]?.handle === handle else { continue }
      if fd.revents & Int16(POLLERR | POLLNVAL | POLLHUP) != 0 {
        watches[id] = nil
        continue
      }
      if fd.revents & Int16(POLLIN) != 0 {
        readReadyWatch(id)
      }
      if watches[id]?.deadline.map({ $0 <= .now }) == true {
        watches[id] = nil
      }
    }
    return watches.keys.sorted().compactMap { watches[$0]?.row }
  }

  private mutating func readReadyWatch(_ id: String) {
    do {
      try watches[id]?.read(id: id)
      // An older keeper ignores the extended W flags and replies with its ordinary status row.
      if let old = watches[id], old.mode != .preview, old.row != nil, old.capabilities.isEmpty {
        let fallback: KeeperDirectory.WatchMode = switch old.mode {
        case .keyboardNotify: .keyboard
        case .keyboard: legacyMode
        default: old.mode == .size && managedSend ? .managed : .preview
        }
        watches[id] = watch(old.endpoint, id: id, mode: fallback)
      }
    } catch {
      watches[id] = nil
    }
  }
}

#if canImport(Darwin)
  /// Coordinates a batch of kqueue read sources plus a timer source and resumes its continuation
  /// only after every cancel handler has completed, guaranteeing no descriptor remains monitored
  /// after return and zero OS threads are blocked.
  private final class ReadWaitGroup: Sendable {
    private struct State {
      var sources: [any DispatchSourceRead] = []
      var timer: (any DispatchSourceTimer)?
      var remaining = 0
      var cancelled = false
      var continuation: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    func start(
      handles: [FileHandle],
      timeoutMilliseconds: Int32,
      queue: DispatchQueue,
      continuation: CheckedContinuation<Void, Never>
    ) {
      let delayMs = max(1, Int(timeoutMilliseconds))
      var readSources: [any DispatchSourceRead] = []
      readSources.reserveCapacity(handles.count)
      var timerSource: (any DispatchSourceTimer)?
      let alreadyCancelled = state.withLock { state -> Bool in
        if state.cancelled {
          return true
        }
        for handle in handles {
          let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
          source.setEventHandler { [weak self] in self?.cancelAll() }
          source.setCancelHandler { [weak self] in self?.oneFinished() }
          readSources.append(source)
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(delayMs))
        timer.setEventHandler { [weak self] in self?.cancelAll() }
        timer.setCancelHandler { [weak self] in self?.oneFinished() }
        timerSource = timer
        state.sources = readSources
        state.timer = timer
        state.remaining = readSources.count + 1
        state.continuation = continuation
        return false
      }
      if alreadyCancelled {
        continuation.resume()
        return
      }
      for source in readSources {
        source.activate()
      }
      timerSource?.activate()
    }

    func cancelAll() {
      let (toCancel, timer) = state.withLock { state -> ([any DispatchSourceRead], (any DispatchSourceTimer)?) in
        guard !state.cancelled else { return ([], nil) }
        state.cancelled = true
        let sources = state.sources
        let timer = state.timer
        state.sources.removeAll()
        state.timer = nil
        return (sources, timer)
      }
      timer?.cancel()
      for source in toCancel {
        source.cancel()
      }
    }

    private func oneFinished() {
      let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
        state.remaining -= 1
        guard state.remaining == 0 else { return nil }
        let pending = state.continuation
        state.continuation = nil
        return pending
      }
      continuation?.resume()
    }
  }
#endif
