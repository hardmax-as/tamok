#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

/// One subscription's transcript (TAM-179): a full replace first, then appended entries, and always an answer.
/// When the session has no transcript, reads keep failing, or one read takes longer than `deadline`, the app gets
/// `transcriptUnavailable` instead of silence, and the stream keeps polling: the next good read sends a full
/// replace, which clears the app's error. A slow read is never started twice; the stream waits for it again.
/// Log lines carry a hash of the session id, a kind and counts, never session content.
struct TranscriptStream {
  static let readDeadline: Duration = .seconds(20)
  static let failuresBeforeReport = 3

  enum Read: Sendable {
    case update(current: [TranscriptEntry], batch: [TranscriptEntry], replace: Bool)
    case unchanged
    case gone
    case notSupported
    case failed(kind: String)
  }

  let sessionId: String
  let registry: SessionRegistry
  let outbox: Outbox
  let attachments: AttachmentService?
  let interval: Duration
  var deadline: Duration = Self.readDeadline
  var log: @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }

  private var sent: [TranscriptEntry]?
  private var reported: WireErrorCode?
  private var failures = 0

  init(
    sessionId: String, registry: SessionRegistry, outbox: Outbox, attachments: AttachmentService?, interval: Duration
  ) {
    self.sessionId = sessionId
    self.registry = registry
    self.outbox = outbox
    self.attachments = attachments
    self.interval = interval
  }

  mutating func run() async {
    while !Task.isCancelled {
      guard let read = await nextRead(), !Task.isCancelled, await handle(read) else { return }
      try? await Task.sleep(for: interval)
    }
  }

  /// One deadline and one result per poll, however long the adapter takes.
  private mutating func nextRead() async -> Read? {
    await withTaskGroup(of: Read?.self) { group in
      group.addTask { [sessionId, registry, attachments, sent] in
        await Self.read(sessionId, registry: registry, attachments: attachments, previous: sent)
      }
      group.addTask { [deadline] in
        try? await Task.sleep(for: deadline)
        return nil
      }
      defer { group.cancelAll() }
      for await event in group {
        if Task.isCancelled {
          return nil
        }
        if let event {
          return event
        }
        report(.adapterFailed, "Reading this conversation is taking too long. The host keeps trying.", kind: "slow")
      }
      return nil
    }
  }

  /// Applies one read. False ends the stream (the session is gone).
  private mutating func handle(_ read: Read) async -> Bool {
    switch read {
    case let .update(current, batch, replace):
      // A timeout invalidated the previous baseline while this delta was being read.
      // The next poll will read against an empty baseline and deliver a complete replacement.
      if reported != nil, !replace {
        return true
      }
      let frames = SubscriptionStreams.transcriptFrames(sessionId, batch, replace: replace)
      for frame in frames {
        outbox.yield(frame)
      }
      if replace || reported != nil {
        let bytes = frames.reduce(0) { $0 + TranscriptFrameBudget.encodedSize($1) }
        log("transcript \(Self.hash(sessionId)): replace=\(replace) entries=\(batch.count) frames=\(frames.count) "
          + "bytes=\(bytes)\(reported == nil ? "" : " (recovered)")")
      }
      sent = current
      failures = 0
      reported = nil
    case .unchanged:
      failures = 0
      // The app was told something is wrong: the next read sends a full replace, which clears it.
      if reported != nil {
        sent = nil
      }
    case .gone:
      outbox.yield(.error(WireError(code: .unknownSession, message: "The session is gone")))
      return false
    case .notSupported:
      failures = 0
      await notSupported()
    case let .failed(kind):
      failures += 1
      if failures >= Self.failuresBeforeReport {
        report(.adapterFailed, "The host could not read this conversation. It keeps trying.", kind: kind)
      }
    }
    return true
  }

  private mutating func notSupported() async {
    // An interactive Codex resume temporarily removes this terminal's transcript, a stored branch can become
    // unreadable during replacement or lose its exact pane match, and a Kimi session is unknown until its process
    // takes the session's lock: show those as empty, not broken.
    if let row = await registry.session(sessionId),
       (row.source == "zmx" && row.agent == "codex") || ["gemini", "pi", "kimi"].contains(row.agent.lowercased())
    {
      if sent != [] {
        outbox.yield(.transcript(sessionId: sessionId, entries: [], replace: true))
        sent = []
      }
      return
    }
    report(.notSupported, "This session has no transcript right now.", kind: "notSupported")
  }

  /// Tells the app once per kind of problem; the next good read sends a full replace either way.
  private mutating func report(_ code: WireErrorCode, _ message: String, kind: String) {
    sent = nil
    guard reported != code else { return }
    reported = code
    let error = WireError(code: code, message: message)
    outbox.yield(.transcriptUnavailable(TranscriptUnavailable(sessionId: sessionId, error: error)))
    log("transcript \(Self.hash(sessionId)): unavailable kind=\(kind) failures=\(failures)")
  }

  static func read(
    _ sessionId: String, registry: SessionRegistry, attachments: AttachmentService?, previous: [TranscriptEntry]?
  ) async -> Read {
    let current: [TranscriptEntry]
    let stream = await registry.transcriptReads.read(sessionId, registry: registry)
    var observer = stream.makeAsyncIterator()
    switch await observer.next() {
    case let .entries(entries): current = entries
    case .gone: return .gone
    case .notSupported: return .notSupported
    case let .failed(kind): return .failed(kind: kind)
    case .cancelled, nil: return .unchanged
    }
    guard var update = SubscriptionStreams.transcriptUpdate(previous: previous, current: current) else {
      return .unchanged
    }
    // A burst too large for one batch becomes a replace with the newest entries, so the app never has a gap.
    if update.replace || TranscriptFrameBudget.encodedSize(update.entries) > SubscriptionStreams.maxBatchBytes {
      update = (SubscriptionStreams.newest(current, within: SubscriptionStreams.maxBatchBytes), true)
    }
    var batch = update.entries
    if let attachments, let session = await registry.session(sessionId) {
      batch = await attachments.addFileSizes(to: batch, session: session, images: registry.transcriptImages)
    }
    return .update(current: current, batch: batch, replace: update.replace)
  }

  static func hash(_ sessionId: String) -> String {
    SHA256.hash(data: Data(sessionId.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
  }
}
