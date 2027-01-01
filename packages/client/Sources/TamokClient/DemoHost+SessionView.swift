import Foundation
import TamokProtocol

/// The demo host's side of the session view: interrupt and send, Paste (TAM-17, TAM-33), and the lines a
/// working agent prints to its screen, which the live card shows (TAM-16).
extension DemoHost {
  func subscribe(sessionId: String, transcript: Bool, screen: Bool) async {
    subscribed.insert(sessionId)
    if transcript, unavailableTranscripts.remove(sessionId) != nil {
      let error = WireError(
        code: .adapterFailed,
        message: "The host could not read this conversation. It keeps trying."
      )
      await emit(.transcriptUnavailable(TranscriptUnavailable(sessionId: sessionId, error: error)))
    } else if transcript {
      let all = transcripts[sessionId] ?? []
      let shown = longTranscripts.contains(sessionId) ? Array(all.suffix(Self.liveWindow)) : all
      let entries = shown.map { DemoFiles.withSizes($0, uploads: uploads) }
      await emit(.transcript(sessionId: sessionId, entries: entries, replace: true))
    }
    if screen, let snapshot = screenSnapshot(sessionId) {
      await emit(.screen(snapshot))
    }
  }

  /// The next transcript subscription for `sessionId` gets `transcriptUnavailable`; the one after it (Retry) gets
  /// the transcript (TAM-179).
  public func makeTranscriptUnavailable(_ sessionId: String) {
    unavailableTranscripts.insert(sessionId)
  }

  func handleKeyboard(_ frame: ClientFrame) async {
    switch frame {
    case let .sendKey(requestId, sessionId, key, _):
      await handleKey(requestId: requestId, sessionId: sessionId, key: key)
    case let .sheetInput(requestId, sessionId, revision, input):
      await handleSheetInput(input, requestId: requestId, sessionId: sessionId, revision: revision)
    case let .paste(requestId, sessionId, _, _):
      await handlePaste(requestId: requestId, sessionId: sessionId)
    default: break
    }
  }

  func handleSheetInput(_ input: TerminalSheetInput, requestId: String, sessionId: String, revision: UUID) async {
    guard let row = sessions[sessionId], row.keyboardRevision == revision, row.acceptsSheetInput else {
      return await emit(.writeResult(requestId: requestId, error: WireError(code: .refused, message: "Reopen Keys.")))
    }
    switch input {
    case let .key(key): await handleKey(requestId: requestId, sessionId: sessionId, key: key)
    case .paste: await emit(.writeResult(requestId: requestId, error: nil))
    }
  }

  func handleSessionView(_ frame: ClientFrame) async {
    switch frame {
    case let .readTranscriptPage(requestId, sessionId, before):
      await handleTranscriptPage(requestId: requestId, sessionId: sessionId, before: before)
    case let .readSendReceipt(requestId, _):
      await emit(.writeResult(
        requestId: requestId,
        error: WireError(code: .adapterFailed, message: "Unknown, check the session")
      ))
    case let .sendToPrompt(requestId, _, _, _):
      await emit(.writeResult(
        requestId: requestId,
        error: WireError(code: .stalePrompt, message: "Needs attention", noSessionInput: true)
      ))
    case let .sizeControl(id, _, _, _):
      await emit(.writeResult(
        requestId: id,
        error: WireError(code: .notSupported, message: "Size control unavailable")
      ))
    case let .setModel(requestId, _, _), let .scheduleModelSwitch(requestId, _, _),
         let .cancelModelSwitch(requestId, _):
      await emit(.writeResult(requestId: requestId, error: WireError(
        code: .notSupported, message: "Connect to a host to change the session model."
      )))
    case let .interruptAndSend(requestId, sessionId, text, _, _):
      await handleInterruptAndSend(requestId: requestId, sessionId: sessionId, text: text)
    case let .liveDraft(requestId, _, _), let .submitLiveDraft(requestId, _, _, _, _, _):
      // No demo session advertises `.liveDraft` (TAM-133), so the app never sends these here.
      await emit(.writeResult(requestId: requestId, error: WireError(
        code: .notSupported, message: "The demo host has no live typing.", noSessionInput: true
      )))
    default:
      await handleQueueFrame(frame)
    }
  }

  private func handleQueueFrame(_ frame: ClientFrame) async {
    switch frame {
    case let .sendQueuedNow(requestId, sessionId, _):
      await handleSendQueuedNow(requestId: requestId, sessionId: sessionId, instance: nil, review: nil)
    case let .deliverReviewedQueue(requestId, sessionId, instance, review):
      await handleSendQueuedNow(requestId: requestId, sessionId: sessionId, instance: instance, review: review)
    default:
      break
    }
  }

  private func handlePaste(requestId: String, sessionId: String) async {
    let accepts = sessions[sessionId]?.capabilities.contains(.sendText) == true
    await emit(.writeResult(
      requestId: requestId,
      error: accepts ? nil : WireError(code: .notSupported, message: "no input")
    ))
  }

  /// Like the host: Esc stops a working agent, then the text is sent; one `writeResult`.
  private func handleInterruptAndSend(requestId: String, sessionId: String, text: String) async {
    if let session = sessions[sessionId], session.capabilities.contains(.sendText), session.state == .working {
      await append(sessionId, .system, "Interrupted by user")
      await update(sessionId) {
        $0.state = .idle
        $0.preview = "Interrupted"
      }
    }
    await handleText(requestId: requestId, sessionId: sessionId, text: text)
  }

  /// Every `liveInterval`, each working session that is open on the phone prints one more line.
  func startLive() {
    #if DEBUG && targetEnvironment(simulator)
      // The composer layout fixture needs a working agent and a stable terminal while XCTest types.
      guard !ProcessInfo.processInfo.arguments.contains("-TamokStaticDemoScreen") else { return }
    #endif
    guard liveTask == nil else {
      return
    }
    let interval = liveInterval
    liveTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)
        guard let self else {
          return
        }
        await liveTick()
      }
    }
  }

  private func liveTick() async {
    for sessionId in subscribed.sorted() where sessions[sessionId]?.state == .working {
      let line = DemoScript.liveSteps[liveStep % DemoScript.liveSteps.count]
      liveStep += 1
      liveLines[sessionId, default: []].append(line)
      liveLines[sessionId] = Array(liveLines[sessionId, default: []].suffix(6))
      if let snapshot = screenSnapshot(sessionId) {
        await emit(.screen(snapshot))
      }
      // The reply streams a sentence per tick, as Claude Code's MessageDisplay hook delivers lines, and stops
      // growing once it is written (a reply ends; the screen lines go on).
      let written = liveReplies[sessionId] ?? ""
      guard let sentence = DemoScript.streamingSentences.first(where: { !written.contains($0) }) else {
        continue
      }
      let reply = (written.isEmpty ? "" : written + " ") + sentence
      liveReplies[sessionId] = reply
      await emit(.streamingText(StreamingText(
        sessionId: sessionId, text: reply, source: .hook, complete: false, truncated: false, updatedAt: Date()
      )))
    }
  }

  /// The agent stopped: its streamed reply goes (the transcript has the final message).
  func endStreaming(_ sessionId: String) async {
    guard liveReplies.removeValue(forKey: sessionId) != nil else {
      return
    }
    await emit(.streamingText(StreamingText(
      sessionId: sessionId, text: "", source: .hook, complete: true, truncated: false, updatedAt: Date()
    )))
  }

  /// Runs `step` after the demo's step delay, like an agent taking its time.
  func later(_ step: @escaping @Sendable () async -> Void) async {
    let delay = stepDelay
    Task {
      try? await Task.sleep(for: delay)
      await step()
    }
  }

  func screenSnapshot(_ sessionId: String) -> ScreenSnapshot? {
    guard let session = sessions[sessionId], session.capabilities.contains(.readScreen) else {
      return nil
    }
    return ScreenSnapshot(
      sessionId: sessionId,
      columns: Self.columns,
      rows: Self.rows,
      vt: DemoScreen.render(session, transcript: transcripts[sessionId] ?? [], live: liveLines[sessionId] ?? []),
      capturedAt: Date()
    )
  }
}

extension DemoHost {
  /// A key: Esc or ^C stops a working session.
  func handleKey(requestId: String, sessionId: String, key: TerminalKey) async {
    guard let session = sessions[sessionId], session.capabilities.contains(.sendKeys) else {
      return await emit(.writeResult(requestId: requestId, error: WireError(code: .notSupported, message: "no keys")))
    }
    await emit(.writeResult(requestId: requestId, error: nil))
    if key == .escape || key == .ctrlC, session.state == .working {
      await append(sessionId, .system, "Interrupted by user")
      await update(sessionId) {
        $0.state = .idle
        $0.preview = "Interrupted"
      }
    }
  }
}
