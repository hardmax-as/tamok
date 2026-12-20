import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// The per-connection outbox: a writer that cannot keep up must not grow host memory without limit, and
/// receipts keep their order.
@Suite(.timeLimit(.minutes(5)))
struct OutboxTests {
  private static let sessions = ["fixture:docs", "fixture:auth", "fixture:tests"]

  @Test func queuedHostUpdatesPreserveTheInitialHandshake() async throws {
    let outbox = Outbox()
    func status(_ name: String) -> ServerFrame {
      .hostStatus(HostStatus(hostName: name, power: nil, asOf: Date(timeIntervalSince1970: 0)))
    }
    let snapshot = ServerFrame.snapshot(seq: 0, sessions: [])
    let delta = ServerFrame.sessionUpdated(seq: 1, session: Self.summary(1))
    outbox.yield(snapshot)
    outbox.yield(status("initial"), coalesce: false)
    outbox.yield(delta)
    outbox.yield(status("intermediate"))
    outbox.yield(status("latest"))
    outbox.finish()
    for expected in [snapshot, status("initial"), delta, status("latest")] {
      let text = try #require(await outbox.next())
      #expect(text == ClientConnection.encode(expected))
    }
    #expect(await outbox.next() == nil)
  }

  @Test func aPausedWriterKeepsChangingSubscriptionsWithinTheBudget() async {
    let budget = Outbox.Budget(bytes: 512 * 1024, frames: 1024)
    let outbox = Outbox(budget: budget)
    var feed = SubscriptionFeed(sessions: Self.sessions)
    var peak = 0
    // Nothing drains the outbox while 1500 polls of three subscribed sessions produce new screens,
    // streaming replies and transcript entries, with a receipt every 100 polls.
    for tick in 0 ..< 1500 {
      feed.poll(tick, into: outbox)
      if tick.isMultiple(of: 100) {
        outbox.yield(.writeResult(requestId: "r\(tick / 100)", error: nil))
      }
      peak = max(peak, outbox.queuedBytes)
      #expect(outbox.queuedFrames <= budget.frames)
    }
    #expect(peak <= budget.bytes)
    #expect(outbox.ending == nil, "replaceable frames coalesce instead of filling the budget")

    // Draining shows every receipt in order and the newest state of each stream.
    outbox.finish()
    let client = await ClientView(draining: outbox)
    #expect(client.receipts == (0 ..< 15).map { "r\($0)" })
    for session in Self.sessions {
      #expect(client.screens[session]?.hasPrefix("line 1499 ") == true)
      #expect(client.transcripts[session] == feed.windows[session])
    }
  }

  @Test func aReaderThatNeverDrainsEndsTheOutboxInsteadOfGrowingIt() async {
    let budget = Outbox.Budget(bytes: 64 * 1024, frames: 10000)
    let outbox = Outbox(budget: budget)
    var seq: UInt64 = 0
    // Deltas are never coalesced: they keep arriving until the budget is spent.
    while outbox.ending == nil, seq < 100_000 {
      seq += 1
      outbox.yield(.sessionUpdated(seq: seq, session: Self.summary(seq)))
      #expect(outbox.queuedBytes <= budget.bytes)
    }
    #expect(outbox.ending == .overflow)
    #expect(seq < 100_000)
    #expect(outbox.queuedBytes == 0 && outbox.queuedFrames == 0, "the queued frames are released")
    outbox.yield(.writeResult(requestId: "late", error: nil))
    #expect(outbox.queuedFrames == 0)
    #expect(await outbox.next() == nil)
    #expect(await outbox.ended() == .overflow)
  }

  @Test func theFrameCountIsBoundedToo() {
    let outbox = Outbox(budget: Outbox.Budget(bytes: 16 * 1024 * 1024, frames: 8))
    for nonce in 0 ..< 8 {
      outbox.yield(.pong(nonce: UInt64(nonce)))
    }
    #expect(outbox.ending == nil && outbox.queuedFrames == 8)
    outbox.yield(.pong(nonce: 8))
    #expect(outbox.ending == .overflow && outbox.queuedFrames == 0)
  }

  @Test func stalledSendLifecycleEndsTheWriterAndReplaysNothing() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let devices = DeviceStore(directory: directory, previewKeys: FixturePreviewKeys())
    let code = try await devices.createPairingCode().code
    let device = try await devices.pair(code: code, deviceName: "Fixture")
    let outbox = Outbox()
    outbox.yield(.pong(nonce: 1))
    outbox.yield(.writeResult(requestId: "behind", error: nil))
    let sends = Mutex(0)
    let cancelled = Mutex(false)
    let clock = LifecycleClock()
    let limit = ClientConnection.sendStallLimit
    // The transport accepts nothing until its task is cancelled.
    async let writer: Void = ClientConnection.writeFrames(
      outbox, devices: devices, deviceId: device.deviceId, clock: clock
    ) { _ in
      sends.withLock { $0 += 1 }
      do {
        try await Task.sleep(for: .seconds(60))
      } catch {
        cancelled.withLock { $0 = true }
        throw error
      }
    }
    try await eventually { clock.sleepers(dueIn: limit) == 1 && sends.withLock { $0 } == 1 }
    clock.advance(by: limit)
    await writer
    #expect(outbox.ending == .stalled)
    #expect(cancelled.withLock { $0 }, "the stalled send is cancelled")
    #expect(sends.withLock { $0 } == 1, "the receipt behind it is not sent again")
    #expect(outbox.queuedFrames == 0)
    #expect(await outbox.ended() == .stalled)
  }

  @Test func aConnectionWhoseOutboxOverflowsIsClosed() async throws {
    // A budget no frame fits: the first frame overflows it.
    let host = try await TestHost.start(outboxBudget: Outbox.Budget(bytes: 16, frames: 1))
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    await client.expectServerClose { frame in
      if case .snapshot = frame {
        Issue.record("an over-budget frame was sent")
      }
    }
    try await eventually { await host.runtime.server.liveClients.count < 1 }
  }

  private static func summary(_ seq: UInt64) -> SessionSummary {
    SessionSummary(
      id: "s\(seq % 7)", title: "Session \(seq)", agent: "codex", source: "fixture", cwd: "/example",
      state: .working, statusSource: .stateFile, updatedAt: Date(), capabilities: [.readTranscript]
    )
  }
}

/// What subscriptions to `sessions` produce on each poll: a new screen, streaming reply and transcript entry.
private struct SubscriptionFeed {
  let sessions: [String]
  /// Each subscription's window: the latest `transcriptLimit` entries.
  var windows: [String: [TranscriptEntry]] = [:]
  private var sent: [String: [TranscriptEntry]] = [:]

  init(sessions: [String]) {
    self.sessions = sessions
  }

  mutating func poll(_ tick: Int, into outbox: Outbox) {
    for session in sessions {
      outbox.yield(.screen(ScreenSnapshot(
        sessionId: session, columns: 80, rows: 24, vt: String(repeating: "line \(tick) ", count: 300),
        capturedAt: Date()
      )))
      outbox.yield(.streamingText(StreamingText(
        sessionId: session, text: "reply \(tick)", source: .hook, complete: false, truncated: false,
        updatedAt: Date()
      )))
      var window = windows[session, default: []]
      window.append(TranscriptEntry(id: "\(session)-\(tick)", role: .assistant, text: "entry \(tick)"))
      window = Array(window.suffix(ClientConnection.transcriptLimit))
      windows[session] = window
      if let update = SubscriptionStreams.transcriptUpdate(previous: sent[session], current: window) {
        for frame in SubscriptionStreams.transcriptFrames(session, update.entries, replace: update.replace) {
          outbox.yield(frame)
        }
      }
      sent[session] = window
    }
  }
}

/// What a client holds after reading everything an outbox delivers.
private struct ClientView {
  var receipts: [String] = []
  var screens: [String: String] = [:]
  var transcripts: [String: [TranscriptEntry]] = [:]

  init(draining outbox: Outbox) async {
    while let frame = await outbox.nextFrame() {
      switch frame {
      case let .writeResult(requestId, _): receipts.append(requestId)
      case let .screen(snapshot): screens[snapshot.sessionId] = snapshot.vt
      case let .transcript(session, entries, replace):
        transcripts[session] = replace ? entries : transcripts[session, default: []] + entries
      default: break
      }
    }
  }
}
