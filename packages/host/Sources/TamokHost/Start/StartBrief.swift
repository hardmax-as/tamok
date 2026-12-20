import Foundation
import TamokProtocol

/// How long a start waits for its new session to accept the brief, and how often it looks.
struct StartBriefWait: Sendable {
  var timeout: Duration = .seconds(30)
  var interval: Duration = .milliseconds(500)
  /// Brief pause after the launched agent first looks idle so its TUI finishes mounting raw-mode paste handling.
  var settleDelay: Duration

  init(timeout: Duration = .seconds(30), interval: Duration = .milliseconds(500), settleDelay: Duration? = nil) {
    self.timeout = timeout
    self.interval = interval
    self.settleDelay = settleDelay ?? (interval < .milliseconds(50) ? .zero : .milliseconds(500))
  }
}

extension StartService {
  /// The brief reaches the new agent through its source's text input (stdin, a socket or an API call), never
  /// through process arguments, and only once the session the start created is at its prompt: running the expected
  /// agent, idle or asking for input, with no permission prompt, trust dialog or question pending. It is sent at
  /// most once. If the session is not ready in time, the start reports that the brief was not sent and the session
  /// stays.
  func deliverBrief(
    _ brief: String,
    sessionId: String,
    sourceId: String,
    expectedAgent: StartAgent? = nil
  ) async throws {
    guard !brief.isEmpty else { return }
    let clock = ContinuousClock()
    let deadline = clock.now + briefWait.timeout
    var settledOnce = false
    while true {
      if let session = await startedSession(sessionId), Self.readyForBrief(session, expectedAgent: expectedAgent) {
        if !settledOnce, briefWait.settleDelay > .zero {
          settledOnce = true
          try await Task.sleep(for: min(briefWait.settleDelay, max(.zero, deadline - clock.now)))
          await registry.refreshAfterWrite(sourceID: sourceId)
          continue
        }
        try await registry.send(text: brief, sessionID: session.id)
        return
      }
      settledOnce = false
      guard clock.now < deadline else {
        throw WireError(
          code: .adapterFailed,
          message: "The session started, but it was not ready for the brief, so the brief was not sent. "
            + "Open the new session to send it.",
          noSessionInput: true
        )
      }
      try await Task.sleep(for: briefWait.interval)
      await registry.refreshAfterWrite(sourceID: sourceId)
    }
  }

  /// The row a start created. A zmx row's ID carries its verified terminal instance, so it exists only once
  /// discovery has seen the new process.
  func startedSession(_ sessionId: String) async -> SessionSummary? {
    guard sessionId.hasPrefix("zmx:") else { return await registry.session(sessionId) }
    return await registry.sessions.first { $0.id.hasPrefix(sessionId + "~") }
  }

  /// Wait briefly for a freshly started zmx tab (when no brief wait will run) so the caller gets the verified row ID.
  func resolveStartedSession(
    _ sessionId: String,
    source: any SessionSource,
    waitForZmx: Bool
  ) async -> SessionSummary? {
    var started = await startedSession(sessionId)
    guard waitForZmx, source is ZmxSource, started == nil else { return started }
    let deadline = ContinuousClock.now + .seconds(2)
    while started == nil, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(100))
      await registry.refreshAfterWrite(sourceID: source.id)
      started = await startedSession(sessionId)
    }
    return started
  }

  static func readyForBrief(_ session: SessionSummary, expectedAgent: StartAgent? = nil) -> Bool {
    if let expectedAgent, session.agent != expectedAgent.rawValue {
      return false
    }
    return session.capabilities.contains(.sendText) && session.pendingPermission == nil
      && (session.state == .idle || session.state == .needsYou(reason: .input))
  }

  static func orderedStartTargets(_ targets: [StartTarget]) -> [StartTarget] {
    targets.filter { $0.sourceId == KeeperSource.sourceID }
      + targets.filter { $0.sourceId != KeeperSource.sourceID }
  }

  func useBriefWait(_ wait: StartBriefWait) {
    briefWait = wait
  }
}
