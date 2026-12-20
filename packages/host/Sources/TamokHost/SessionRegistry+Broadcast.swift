import Foundation
import TamokProtocol

/// A revision identifies an ordinary agent-message channel. Only its owner may compare and consume it.
/// Terminal adapters use the separately reviewed paste, recheck and submit operation below.
/// Changes of agent, turn, prompt or dialog invalidate the revision, even if the session becomes idle again.
public protocol BroadcastSource: AnyObject, SessionSource {
  func broadcast(_ text: String, sessionID: String, revision: UUID) async throws
}

struct BroadcastOffer {
  struct Snapshot: Equatable {
    let sourceID: ObjectIdentifier
    let sourceRevision: UUID
    let terminal: TerminalBroadcastRecipient?
    let nativeID: String?
    let terminalInstance: UUID?
    let title: String
    let state: SessionState
    let cwd: String?
    let repo: String?
    let updatedAt: Date
  }

  let snapshot: Snapshot
  let revision = UUID()

  static var changed: WireError {
    WireError(code: .refused, message: "The recipient or its state changed.", noSessionInput: true)
  }
}

extension SessionRegistry {
  func decorateBroadcasts(_ next: inout [String: SessionSummary], hookRevisions: [String: UUID]) {
    consumedBroadcasts = consumedBroadcasts.filter { next[$0.key] != nil }
    let nativeIDs = next.values.compactMap(\.agentSessionID)
    let duplicates = Set(Dictionary(grouping: nativeIDs, by: { $0 }).filter { $0.value.count > 1 }.keys)
    var offers: [String: BroadcastOffer] = [:]
    for (id, var row) in next {
      let terminal = terminalRecipients[id]
      let rawRevision: UUID? = if routes[id]?.source is any TerminalBroadcastSource {
        terminal.flatMap { evidence(for: $0, row: row, hookRevisions: hookRevisions) }
      } else {
        row.broadcastRevision
      }
      row.broadcastRevision = nil
      defer { next[id] = row }
      guard let rawRevision, AgentKind(rawValue: row.agent) != nil, let state = row.broadcastState,
            let source = routes[id]?.source, sources.contains(where: { ($0 as AnyObject) === (source as AnyObject) }),
            source is any BroadcastSource || (terminal != nil && source is any TerminalBroadcastSource),
            consumedBroadcasts[id] != rawRevision,
            row.agentSessionID.map(duplicates.contains) != true,
            !modelBusy.contains(id), modelPending[id] == nil
      else { continue }
      let snapshot = BroadcastOffer.Snapshot(
        sourceID: ObjectIdentifier(source as AnyObject),
        sourceRevision: rawRevision,
        terminal: terminal,
        nativeID: row.agentSessionID,
        terminalInstance: row.terminalInstance,
        title: row.title,
        state: state,
        cwd: row.cwd,
        repo: row.repoRoot,
        updatedAt: row.updatedAt
      )
      let offer: BroadcastOffer = if let previous = broadcastOffers[id], previous.snapshot == snapshot {
        previous
      } else {
        BroadcastOffer(snapshot: snapshot)
      }
      row.broadcastRevision = offer.revision
      offers[id] = offer
    }
    broadcastOffers = offers
  }

  /// A poll time, a synthetic hook row and an OSC app label alone cannot authorize input.
  private func evidence(
    for recipient: TerminalBroadcastRecipient, row: SessionSummary, hookRevisions: [String: UUID]
  ) -> UUID? {
    guard row.agentSessionID == recipient.nativeID, row.agent == recipient.agent.rawValue,
          row.state == .idle || row.state == .done, row.pendingPermission == nil else { return nil }
    let signal = signals[recipient.nativeID]
    let date: Date
    let revision: UUID?
    switch row.statusSource {
    case .hook:
      guard let signal, signal.agent == recipient.agent, signal.atInputPrompt,
            [.idle, .done].contains(signal.state) else { return nil }
      date = signal.at
      revision = hookRevisions[recipient.nativeID]
    case .programStatus:
      guard let status = recipient.status else { return nil }
      date = status.at
      revision = status.revision
    default: return nil
    }
    let age = now().timeIntervalSince(date)
    let started = Double(recipient.process.seconds) + Double(recipient.process.micros) / 1_000_000
    guard date.timeIntervalSince1970 >= started, (0 ... 15).contains(age) else { return nil }
    return revision
  }

  func broadcast(_ text: String, sessionID: String, revision: UUID) async throws {
    guard BroadcastMessage.isValid(text) else {
      throw WireError(code: .refused, message: "Invalid broadcast message.", noSessionInput: true)
    }
    await recompute()
    guard let offer = broadcastOffers[sessionID], offer.revision == revision, let route = routes[sessionID],
          sendingBroadcasts.insert(sessionID).inserted else { throw BroadcastOffer.changed }
    defer { sendingBroadcasts.remove(sessionID) }
    if let terminal = route.source as? any TerminalBroadcastSource, let recipient = offer.snapshot.terminal {
      guard let writer = await terminal.broadcastWriter(route.rawID, for: recipient)
      else { throw BroadcastOffer.changed }
      do {
        try await writer.send(text) {
          await self.ready(route, sessionID, revision)
        }
      } catch let error as WireError where error.noSessionInput == true {
        throw error
      } catch {
        consumedBroadcasts[sessionID] = offer.snapshot.sourceRevision
        await recompute()
        throw error
      }
      consumedBroadcasts[sessionID] = offer.snapshot.sourceRevision
    } else if let source = route.source as? any BroadcastSource {
      try await source.broadcast(text, sessionID: route.rawID, revision: offer.snapshot.sourceRevision)
    } else {
      throw BroadcastOffer.changed
    }
    await refresh(sourceID: route.source.id)
  }

  private func ready(_ route: Route, _ id: String, _ revision: UUID) async -> Bool {
    guard !Task.isCancelled, await load(route.source),
          let terminal = route.source as? any TerminalBroadcastSource,
          let current = await terminal.broadcastRecipient(route.rawID), current == terminalRecipients[id]
    else { return false }
    await recompute()
    return !Task.isCancelled && broadcastOffers[id]?.revision == revision
  }
}

public extension ClaudeHookEvent {
  var atInputPrompt: Bool {
    root && (kind == .stop || kind == .notification(type: "idle_prompt"))
  }
}
