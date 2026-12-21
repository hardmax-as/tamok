import Foundation
import TamokProtocol

/// Verified screen-dialog state for a Rosta (`KeeperSource`) session.
struct KeeperScreenPrompt: Sendable {
  let question: ClaudeTranscriptQuestion?
  let dialog: ScreenDialog
  let endpoint: KeeperDirectory.Endpoint
  let appearance: UUID
  let firstSeen: Date
  var confirmedAt: Date

  init(dialog: ScreenDialog, endpoint: KeeperDirectory.Endpoint, question: ClaudeTranscriptQuestion?) {
    self.question = question
    self.dialog = dialog
    self.endpoint = endpoint
    appearance = UUID()
    let now = Date()
    firstSeen = now
    confirmedAt = now
  }

  var id: String {
    dialog.id + "-" + appearance.uuidString.lowercased()
  }

  var isVerifiedAnswerable: Bool {
    if question != nil {
      return true
    }
    return dialog.completeDetail != nil || dialog.refusalChoice != nil
  }

  func canAnswer(_ decision: PermissionDecision, reviewedLiveTerminal: Bool) -> Bool {
    if question != nil {
      return true
    }
    switch decision {
    case .deny:
      return true
    case let .answer(choice):
      guard dialog.choices.contains(choice) else { return false }
      if dialog.refusalChoice != nil, choice == dialog.refusalChoice {
        return true
      }
      if PermissionRequest.isStandingChoice(choice) {
        return false
      }
      return dialog.completeDetail != nil || reviewedLiveTerminal
    case .allow, .customAnswer:
      return false
    }
  }

  var permission: PermissionRequest {
    if var card = question?.card {
      card.id = id
      card.askedAt = firstSeen
      return card
    }
    return dialog.permissionRequest(askedAt: firstSeen, id: id)
  }

  func apply(to summary: inout SessionSummary, writable: Bool) {
    let keepProgramStatus = if summary.statusSource == .programStatus, case .needsYou = summary.state {
      true
    } else {
      false
    }
    // The screen cannot tell an approval from a question. The agent's own report can.
    if summary.state != .needsYou(reason: .permission) {
      summary.state = .needsYou(reason: .question)
    }
    if !keepProgramStatus {
      summary.statusSource = .heuristic
    }
    summary.pendingPermission = permission
    if writable {
      summary.capabilities.insert(.answerPermission)
    } else {
      summary.capabilities.remove(.answerPermission)
      summary.pendingPermission?.refusalChoice = nil
    }
    summary.updatedAt = max(summary.updatedAt, confirmedAt)
  }

  func continues(as next: KeeperScreenPrompt) -> Bool {
    endpoint == next.endpoint
      && dialog.id == next.dialog.id && dialog.context == next.dialog.context
      && dialog.completeDetail == next.dialog.completeDetail
      && dialog.refusalChoice == next.dialog.refusalChoice && question == next.question
  }
}

extension KeeperSource {
  /// Kept at 512 bytes (half of macOS's 1,024-byte kernel PTY input queue) so a single non-blocking PTY write
  /// inside `tamok-keeper` never truncates a long paste on macOS.
  static let maxRawChunkBytes = 512
  private static let rawChunkPause: Duration = .milliseconds(15)
  private static let ptyBusyRetryPause: Duration = .milliseconds(25)
  private static let maxPtyBusyRetries = 8
  private static let maxSpentPrompts = 64

  /// Scaled settle delay between the final bracketed-paste chunk and Enter (`\r`) so Ink/Node TUIs such as
  /// Claude Code finish ingesting multi-line and multi-kilobyte pastes before Enter arrives.
  static func pasteSettleDelay(byteCount: Int) -> Duration {
    let extraMs = (max(0, byteCount) / 1024) * 50
    return .milliseconds(min(600, max(150, 150 + extraMs)))
  }

  func send(text: String, sessionID: String) async throws {
    guard monitor.managedSend else { throw SourceError.notSupported }
    guard let (endpoint, peer) = monitor.controlTarget(for: sessionID) else { throw KeeperInput.noGrant }
    let utf8 = Array(text.utf8)
    guard !utf8.isEmpty, utf8.allSatisfy({ $0 == 9 || $0 == 10 || ($0 >= 32 && $0 != 127) }) else {
      throw WireError(
        code: .refused,
        message: "Managed Send permits text, tabs and newlines only.",
        noSessionInput: true
      )
    }
    guard text.count <= WireLimits.maxComposerCharacters else {
      throw WireError(code: .tooLarge, message: "Message exceeds the composer character limit.", noSessionInput: true)
    }
    let preferManagedClaim = !monitor.rawKeys || (utf8.count < Self.maxRawChunkBytes && !text.contains("\n"))
    if preferManagedClaim, utf8.count < 1024 {
      let bytes = try KeeperInput.payload(text)
      if let handle = directory.connect(endpoint, name: sessionID, request: .claim(length: bytes.count, peer: peer)) {
        defer { try? handle.close() }
        do {
          try await KeeperInput
            .deliver(bytes, to: handle) { [directory] in directory.contains(endpoint, name: sessionID) }
          return
        } catch let error as WireError where error == KeeperInput.noGrant {
          // A local Workspace tab may currently hold the exclusive controller slot; fall through to verified rawInput.
        }
      }
    }
    try await sendBracketedViaRawInput(text: text, submit: true, endpoint: endpoint, peer: peer, sessionID: sessionID)
  }

  func send(key: TerminalKey, sessionID: String) async throws {
    guard monitor.rawKeys,
          let (endpoint, peer) = monitor.controlTarget(for: sessionID, needs: .sendKeys)
    else { throw SourceError.notSupported }
    let bytes = Array(ZmxParsers.bytes(for: key).utf8)
    try await deliverRawInput(bytes, to: endpoint, peer: peer, sessionID: sessionID)
  }

  func paste(text: String, sessionID: String) async throws {
    guard monitor.rawKeys,
          let (endpoint, peer) = monitor.controlTarget(for: sessionID, needs: .sendKeys)
    else { throw SourceError.notSupported }
    try await sendBracketedViaRawInput(text: text, submit: false, endpoint: endpoint, peer: peer, sessionID: sessionID)
  }

  /// Explicitly closes a managed Tamok Rosta keeper session on user confirmation.
  /// Always verifies the keeper PID belongs to an owned `tamok-keeper` process before signalling.
  func closeSession(sessionID: String, force: Bool) async throws {
    guard monitor.managedSend else { throw SourceError.notSupported }
    guard let endpoint = monitor.screenEndpoint(for: sessionID),
          let pid = monitor.processRoots()[sessionID]?.first, pid > 0
    else { throw SourceError.unknownSession(sessionID) }
    guard RostaSession.isOwnedKeeperProcess(pid: pid) else {
      throw WireError(code: .refused, message: "Refusing to close an unverified process.")
    }
    if PlatformC.kill(pid, SIGTERM) != 0, errno != ESRCH {
      throw WireError(code: .adapterFailed, message: "Could not close this terminal session.")
    }
    let gracefulDeadline = ContinuousClock.now + .milliseconds(2500)
    while ContinuousClock.now < gracefulDeadline, !RostaCreate.isAbandonedSocket(endpoint.path) {
      try await Task.sleep(for: .milliseconds(25))
    }
    if !RostaCreate.isAbandonedSocket(endpoint.path) {
      guard force, RostaSession.isOwnedKeeperProcess(pid: pid) else {
        throw WireError(code: .adapterFailed, message: "The terminal did not close cleanly. Try again to force close.")
      }
      _ = PlatformC.kill(pid, SIGKILL)
      let forceDeadline = ContinuousClock.now + .seconds(1)
      while ContinuousClock.now < forceDeadline, !RostaCreate.isAbandonedSocket(endpoint.path) {
        try await Task.sleep(for: .milliseconds(25))
      }
    }
    let sessionDir = URL(fileURLWithPath: endpoint.path).deletingLastPathComponent().path
    RostaCreate.cleanupSessionDirectory(sessionDir)
  }

  func approvalEvidence(permissionID: String, sessionID: String) async throws -> Data {
    guard let prompt = prompts[sessionID], prompt.id == permissionID,
          let detail = prompt.dialog.completeDetail else { throw SourceError.stalePrompt }
    return Data(detail.utf8)
  }

  func answer(permissionID: String, decision: PermissionDecision, sessionID: String) async throws {
    try await answer(permissionID: permissionID, decision: decision, sessionID: sessionID, reviewedLiveTerminal: false)
  }

  func answer(
    permissionID: String,
    decision: PermissionDecision,
    sessionID: String,
    reviewedLiveTerminal: Bool
  ) async throws {
    if case .allow = decision {
      throw SourceError.notSupported
    }
    guard monitor.managedSend else { throw SourceError.notSupported }
    guard let (endpoint, peer) = monitor.controlTarget(for: sessionID, needs: .sendText) else {
      throw KeeperInput.noGrant
    }
    guard let prompt = prompts[sessionID], prompt.id == permissionID, prompt.endpoint == endpoint,
          !spentPrompts.contains(prompt.appearance)
    else { throw SourceError.stalePrompt }
    if case let .answer(choice) = decision, !prompt.dialog.choices.contains(choice) {
      throw SourceError.stalePrompt
    }
    guard prompt.canAnswer(decision, reviewedLiveTerminal: reviewedLiveTerminal) else {
      throw WireError(
        code: .refused,
        message: "Open the live terminal to inspect and answer this request.",
        noSessionInput: true
      )
    }
    let action = try VerifiedScreenAnswer.action(
      for: decision,
      dialog: prompt.dialog,
      hasQuestion: prompt.question != nil,
      reviewedLiveTerminal: reviewedLiveTerminal
    )
    guard let snapshot = try await freshScreen(sessionID: sessionID),
          let liveDialog = ScreenDialog.parse(RostaText.stripANSI(Data(snapshot.vt.utf8)))
    else { throw SourceError.stalePrompt }
    let liveQuestion = ClaudeTranscriptQuestion.read(identities[sessionID]?.enrichment, dialog: liveDialog)
    let livePrompt = KeeperScreenPrompt(dialog: liveDialog, endpoint: endpoint, question: liveQuestion)
    guard let current = prompts[sessionID], current.appearance == prompt.appearance,
          !spentPrompts.contains(prompt.appearance),
          prompt.continues(as: livePrompt),
          livePrompt.canAnswer(decision, reviewedLiveTerminal: reviewedLiveTerminal)
    else {
      throw WireError(
        code: .refused,
        message: "The prompt changed before your tap arrived. Check the updated request.",
        noSessionInput: true
      )
    }
    prompts[sessionID] = nil
    spentPrompts = Array((spentPrompts + [prompt.appearance]).suffix(Self.maxSpentPrompts))
    try await deliver(action, to: endpoint, peer: peer, sessionID: sessionID)
  }

  private func deliver(
    _ action: VerifiedScreenAnswer.Action,
    to endpoint: KeeperDirectory.Endpoint,
    peer: Data,
    sessionID: String
  ) async throws {
    switch action {
    case let .keys(bytes):
      try await deliverRawInput(Array(bytes), to: endpoint, peer: peer, sessionID: sessionID)
    case let .customOption(digit, text):
      try await deliverRawInput(Array(digit), to: endpoint, peer: peer, sessionID: sessionID)
      try await Task.sleep(for: .milliseconds(150))
      try await sendBracketedViaRawInput(text: text, submit: true, endpoint: endpoint, peer: peer, sessionID: sessionID)
    }
  }

  func refreshScreenPrompts(rows: [SessionSummary]) async {
    guard identity != nil, ContinuousClock.now >= nextPromptScan else { return }
    nextPromptScan = .now + .seconds(2)
    var next: [String: KeeperScreenPrompt] = [:]
    for row in rows {
      guard identities[row.id]?.agent != nil,
            let endpoint = monitor.screenEndpoint(for: row.id)
      else { continue }
      guard let snapshot = try? await screen(sessionID: row.id) else {
        if let existing = prompts[row.id], existing.endpoint == endpoint {
          next[row.id] = existing
        }
        continue
      }
      let plain = RostaText.stripANSI(Data(snapshot.vt.utf8))
      guard let dialog = parsedScreens.dialog(for: row.id, screen: plain) else { continue }
      let question = ClaudeTranscriptQuestion.read(identities[row.id]?.enrichment, dialog: dialog)
      let candidate = KeeperScreenPrompt(dialog: dialog, endpoint: endpoint, question: question)
      if var previous = prompts[row.id], previous.continues(as: candidate) {
        previous.confirmedAt = Date()
        next[row.id] = previous
      } else {
        next[row.id] = candidate
      }
    }
    parsedScreens.endPass()
    prompts = next
  }

  private func sendBracketedViaRawInput(
    text: String, submit: Bool, endpoint: KeeperDirectory.Endpoint, peer: Data, sessionID: String
  ) async throws {
    let chunks = ZmxParsers.textChunks(text)
    guard let pasteChunk = chunks.first else { return }
    let pasteBytes = Array(pasteChunk.utf8)
    try await deliverRawInput(pasteBytes, to: endpoint, peer: peer, sessionID: sessionID)
    guard submit else { return }
    try await Task.sleep(for: Self.pasteSettleDelay(byteCount: pasteBytes.count))
    try await deliverRawInput([13], to: endpoint, peer: peer, sessionID: sessionID)
  }

  private func deliverRawInput(
    _ bytes: [UInt8], to endpoint: KeeperDirectory.Endpoint, peer: Data, sessionID: String
  ) async throws {
    guard !bytes.isEmpty else { return }
    for offset in stride(from: 0, to: bytes.count, by: Self.maxRawChunkBytes) {
      if offset > 0 {
        try await Task.sleep(for: Self.rawChunkPause)
      }
      let chunk = Array(bytes[offset ..< min(offset + Self.maxRawChunkBytes, bytes.count)])
      try await deliverRawChunk(chunk, to: endpoint, peer: peer, sessionID: sessionID)
    }
  }

  private func deliverRawChunk(
    _ chunk: [UInt8], to endpoint: KeeperDirectory.Endpoint, peer: Data, sessionID: String
  ) async throws {
    for attempt in 0 ... Self.maxPtyBusyRetries {
      guard let handle = directory.connect(
        endpoint, name: sessionID, request: .rawInput(length: chunk.count, peer: peer)
      ) else { throw KeeperInput.noGrant }
      defer { try? handle.close() }
      do {
        try await KeeperInput
          .deliver(chunk, to: handle) { [directory] in directory.contains(endpoint, name: sessionID) }
        return
      } catch let error as WireError where error == KeeperInput.ptyBusy && attempt < Self.maxPtyBusyRetries {
        // `0x46` ('F') confirms zero bytes of this chunk reached the PTY (buffer momentarily full); wait and retry.
        try await Task.sleep(for: Self.ptyBusyRetryPause)
      }
    }
  }
}
