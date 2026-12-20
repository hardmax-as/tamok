import Foundation
import TamokClient
import TamokProtocol

/// Each transport is one connection. Only this disposable fixture's inventory survives reconnect.
actor FixtureMachine {
  nonisolated let identity: InboxHost
  private var generation: UInt64 = 0
  private(set) var rejectedFrameCount = 0
  private(set) var focusedTerminal: String?
  private(set) var subscribeCounts: [String: Int] = [:]
  private(set) var unsubscribeCounts: [String: Int] = [:]
  /// Parked and snoozed sessions (TAM-138): host state, as a real host keeps it. Never a session write.
  private var parking: [String: SessionParking] = [:]
  private var waiting: Set<String> = []
  private var seq: UInt64 = 0

  init(id: String, name: String) {
    identity = InboxHost(id: id, name: name)
  }

  nonisolated func makeTransport() -> any HostTransport {
    FixtureTransport(machine: self)
  }

  func respond(to frame: ClientFrame, queue: FrameQueue<ServerFrame>) async throws(ConnectionError) {
    switch frame {
    case .hello:
      generation += 1
      let review = session("review", title: "Review trail notes")
      let check = generation == 1
        ? session("check", title: "Check route names")
        : session("map", title: "Read updated map")
      seq = generation * 2
      await queue.push(.snapshot(seq: seq, sessions: [review, check]))
      if identity.id == "ridge" {
        waiting = ["review"]
        seq += 1
        await queue.push(.sessionUpdated(seq: seq, session: session("review", title: review.title)))
      }
    case let .subscribe(id, transcript, screen):
      await sendSubscription(id, transcript: transcript, screen: screen, queue: queue)
    case let .viewing(nil, terminal):
      focusedTerminal = terminal
    case let .ping(nonce):
      await queue.push(.pong(nonce: nonce))
    case let .unsubscribe(id):
      unsubscribeCounts[id, default: 0] += 1
    default:
      rejectedFrameCount += 1
      throw .server(WireError(code: .notSupported, message: "This fixture supports reads only."))
    }
  }

  private func sendSubscription(_ id: String, transcript: Bool, screen: Bool, queue: FrameQueue<ServerFrame>) async {
    let current = id == "review" || id == (generation == 1 ? "check" : "map")
    guard current else { return }
    subscribeCounts[id, default: 0] += 1
    let origin = "\(identity.name) · \(id)"
    if transcript {
      let entry = TranscriptEntry(id: "report", role: .assistant, text: "\(origin) transcript.")
      var entries = [entry]
      if id != "review" {
        entries += (1 ... 30).map { line in
          TranscriptEntry(id: "route-\(line)", role: .tool, text: "Route \(line) checked on \(identity.name).")
        }
      }
      await queue.push(.transcript(sessionId: id, entries: entries, replace: true))
    }
    if screen {
      let snapshot = ScreenSnapshot(
        sessionId: id, columns: 80, rows: 24, vt: "\(origin) screen, pass \(generation).", capturedAt: Date()
      )
      await queue.push(.screen(snapshot))
    }
  }

  private func session(_ id: String, title: String) -> SessionSummary {
    var session = SessionSummary(
      id: id, title: title, agent: "Fixture agent", source: "fixture", cwd: "/fixtures/trails",
      state: .working, statusSource: .hook, updatedAt: Date(), repoRoot: "/fixtures/trails",
      branch: "main", preview: "\(identity.name) · \(id) preview.",
      capabilities: [.readTranscript, .readScreen, .park]
    )
    session.parking = parking[id]
    if waiting.contains(id) {
      session.state = .needsYou(reason: .question)
    }
    return session
  }

  /// Parking frames come here from the transport, not through `respond`, which rejects every other write.
  func park(_ frame: ClientFrame, queue: FrameQueue<ServerFrame>) async {
    switch frame {
    case let .parkSession(requestId, id, until):
      guard !waiting.contains(id) else {
        let refusal = WireError(code: .refused, message: "This session needs you. Answer it before parking it.")
        await queue.push(.writeResult(requestId: requestId, error: refusal))
        return
      }
      parking[id] = SessionParking(since: Date(), until: until)
      await pushParking(id, requestId: requestId, queue: queue)
    case let .unparkSession(requestId, id):
      parking[id] = nil
      await pushParking(id, requestId: requestId, queue: queue)
    default:
      break
    }
  }

  private func pushParking(_ id: String, requestId: String, queue: FrameQueue<ServerFrame>) async {
    let titles = ["review": "Review trail notes", "check": "Check route names", "map": "Read updated map"]
    if let title = titles[id] {
      seq += 1
      await queue.push(.sessionUpdated(seq: seq, session: session(id, title: title)))
    }
    await queue.push(.writeResult(requestId: requestId, error: nil))
  }
}

private nonisolated struct FixtureTransport: HostTransport {
  let machine: FixtureMachine
  let queue = FrameQueue<ServerFrame>()

  func connect() async throws(ConnectionError) {}

  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    switch frame {
    case .parkSession, .unparkSession:
      await machine.park(frame, queue: queue)
    default:
      try await machine.respond(to: frame, queue: queue)
    }
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    guard let frame = await queue.next() else { throw .closed }
    return frame
  }

  func close() async {
    await queue.close()
  }
}
