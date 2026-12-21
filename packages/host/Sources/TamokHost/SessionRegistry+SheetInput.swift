import Foundation
import TamokProtocol

struct SheetOffer {
  let source: ObjectIdentifier
  let recipient: SheetRecipient
  let revision = UUID()
}

extension SessionRegistry {
  func decorateSheetInput(_ rows: inout [String: SessionSummary]) {
    var offers: [String: SheetOffer] = [:]
    for (id, var row) in rows {
      row.keyboardRevision = nil
      defer { rows[id] = row }
      guard row.acceptsSheetInput, let route = routes[id], let recipient = route.sheetRecipient,
            recipient.nativeID == row.agentSessionID, recipient.shell == row.terminalInstance,
            let source = route.source as? any TerminalSheetSource, registeredSheetSource(source) else { continue }
      let identity = ObjectIdentifier(source)
      let offer: SheetOffer = if let previous = sheetOffers[id], previous.source == identity,
                                 previous.recipient == recipient
      {
        previous
      } else {
        SheetOffer(source: identity, recipient: recipient)
      }
      offers[id] = offer
      row.keyboardRevision = offer.revision
    }
    sheetOffers = offers
  }

  func sheetInput(_ input: TerminalSheetInput, sessionID: String, revision: UUID) async throws {
    guard let offer = sheetOffers[sessionID], offer.revision == revision, let route = routes[sessionID],
          let source = route.source as? any TerminalSheetSource,
          registeredSheetSource(source) else { throw Self.sheetChanged }
    let check = TerminalInputCheck(registry: self, session: sessionID) { readScreen in
      try await self.verifySheetInput(
        sessionID, rawID: route.rawID, source: source, offer: offer, readScreen: readScreen
      )
    }
    try await TerminalInputCheck.$current.withValue(check) {
      switch input {
      case let .key(key): try await send(key: key, sessionID: sessionID, instance: offer.recipient.shell)
      case let .paste(text): try await paste(text: text, sessionID: sessionID, instance: offer.recipient.shell)
      }
    }
  }

  private func verifySheetInput(
    _ id: String, rawID: String, source: any TerminalSheetSource, offer: SheetOffer, readScreen: Bool
  ) async throws {
    // Re-read the native conversation after the adapter has acquired its peer or prepared its paste buffer.
    guard registeredSheetSource(source), await load(source) else { throw Self.sheetChanged }
    await recompute()
    guard sheetOffers[id]?.revision == offer.revision else { throw Self.sheetChanged }
    if readScreen {
      let screen = try await source.sheetScreen(rawID)
      do {
        try TerminalInputCheck.requireClear(screen, agent: session(id)?.agent)
      } catch {
        // A briefly visible dialog invalidates an outstanding sheet even if it clears before the next poll.
        if sheetOffers[id]?.revision == offer.revision {
          sheetOffers[id] = nil
        }
        throw Self.sheetChanged
      }
    }
    guard await source.currentSheetRecipient(rawID) == offer.recipient else {
      if sheetOffers[id]?.revision == offer.revision {
        sheetOffers[id] = nil
      }
      throw Self.sheetChanged
    }
    guard !Task.isCancelled, registeredSheetSource(source),
          sheetOffers[id]?.revision == offer.revision else { throw Self.sheetChanged }
  }

  private func registeredSheetSource(_ source: any TerminalSheetSource) -> Bool {
    sources.contains { ($0 as AnyObject) === source }
  }

  static let sheetChanged = WireError(
    code: .refused, message: "The terminal recipient or prompt changed. Reopen Keys.", noSessionInput: true
  )
}
