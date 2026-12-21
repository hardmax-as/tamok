import Foundation

/// A rosta viewer can end while its keeper and child run on: the keeper drops a viewer that falls a full output FIFO
/// behind (a burst of redraw while the terminal view is busy), and `rosta detach` releases the controller. Workspace
/// then reattaches the same view, a few times with a short backoff, and each grant repaints the screen from the
/// keeper's grid. Only a keeper that is gone, or one that keeps dropping the viewer, ends in the disconnected state.
nonisolated struct LocalRostaReattach {
  /// The pause before each try of one burst.
  static let delays: [Duration] = [.zero, .milliseconds(150), .milliseconds(400), .milliseconds(800)]
  /// A viewer dropped again after this long starts a new burst of tries.
  static let burst: Duration = .seconds(10)
  /// Fed to the view before a reattach. The keeper cut the old stream at any byte, and its grid only turns modes on:
  /// CAN ends a half-sent sequence; then leave the alternate screen; stop mouse and focus reporting, bracketed paste,
  /// synchronized output, kitty keyboard flags and modifyOtherKeys; and soft-reset (DECSTR), which also shows the
  /// cursor and turns off application cursor keys and keypad.
  static let reset = Array(
    ("\u{18}\u{1B}[?1049l\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1004l\u{1B}[?1006l\u{1B}[?1015l"
      + "\u{1B}[?2004l\u{1B}[?2026l\u{1B}[=0;1u\u{1B}[>4;0m\u{1B}[!p").utf8
  )

  let started: ContinuousClock.Instant
  var tries = 0
}

extension LocalWorkspace {
  func rostaViewerEnded(_ shell: LocalShell, on view: LocalTerminal, reason: LocalRostaTransport.Disconnect) {
    switch reason {
    case .dropped:
      if !reattachRosta(shell, on: view) {
        viewerEnded(shell)
      }
    case .busy:
      // Another controller holds the keyboard, such as a terminal's `rosta attach`: reattaching would only race it.
      viewerEnded(
        shell,
        message: "Another viewer controls this terminal, such as rosta attach in a terminal. "
          + "Choose Resume Terminal to take it back after it detaches."
      )
    case .released:
      viewerEnded(shell, message: "rosta detach released this terminal. Choose Resume Terminal to attach again.")
    case .inputOverflow:
      viewerEnded(
        shell,
        message: "The program stopped reading input, so Workspace dropped the input that was waiting for it. "
          + "Choose Resume Terminal to reconnect."
      )
    }
  }

  /// Reattaches the same view to a rosta keeper that dropped it while it still runs, after the burst's next pause.
  /// The new transport exists at once, so input typed during the pause arrives after the grant; the view keeps its
  /// scrollback, focus and input routing, and the grant repaints the screen. False when the keeper is gone or the
  /// burst used up its tries, so the caller shows the disconnected state.
  func reattachRosta(_ shell: LocalShell, on view: LocalTerminal) -> Bool {
    guard shell.effectiveBackend == .rosta, let rosta, let identity = shell.socket,
          LocalRosta.isLive(socket: rosta.socketPath(for: shell.name), expectedIdentity: identity)
    else { return false }
    let now = ContinuousClock.now
    var burst = rostaReattach[shell.id] ?? LocalRostaReattach(started: now)
    if burst.started.duration(to: now) >= LocalRostaReattach.burst {
      burst = LocalRostaReattach(started: now)
    }
    guard burst.tries < LocalRostaReattach.delays.count else { return false }
    let delay = LocalRostaReattach.delays[burst.tries]
    burst.tries += 1
    rostaReattach[shell.id] = burst
    view.dataReceived(slice: LocalRostaReattach.reset[...])
    startRostaProcess(on: view, shell: shell, rosta: rosta, after: delay)
    return true
  }
}
