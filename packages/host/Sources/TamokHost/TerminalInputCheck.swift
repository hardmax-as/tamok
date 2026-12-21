import Foundation
import Synchronization
import TamokProtocol

/// The registry and session selected by this client operation. Adapters check again at each physical write,
/// including after peer verification, buffer loading or a paste-to-Enter delay.
final class TerminalInputCheck: Sendable {
  @TaskLocal static var current: TerminalInputCheck?
  let registry: SessionRegistry
  let session: String
  private let verifyRecipient: (@Sendable (Bool) async throws -> Void)?
  private let attempted = Mutex(false)
  private let agentName = Mutex<String?>(nil)
  /// The session's agent at the last `check`, for the adapters that read the screen themselves.
  private var agent: String? {
    agentName.withLock { $0 }
  }

  init(registry: SessionRegistry, session: String, verifyRecipient: (@Sendable (Bool) async throws -> Void)? = nil) {
    self.verifyRecipient = verifyRecipient
    self.registry = registry
    self.session = session
  }

  static func verify() async throws {
    guard let current else { return }
    try await current.check(adapterReadsScreen: false)
  }

  func check(adapterReadsScreen: Bool, terminal: (any InteractiveTerminal)? = nil) async throws {
    do {
      try await verifyRecipient?(true)
      try await registry.requireUnpromptedInput(session)
      let agent = await registry.session(session)?.agent
      agentName.withLock { $0 = agent }
      if !adapterReadsScreen {
        let screen: String?
        if let direct = try await terminal?.inputScreen() {
          screen = direct
        } else {
          let route = try await registry.route(for: session, needs: [])
          screen = try await route.source.inputScreen(sessionID: route.rawID)
        }
        try Self.requireClear(screen, agent: agent)
        try await recheckRecipientAfterScreen()
        guard registry.unpromptedSessions.withLock({ $0.contains(session) }) else { throw Self.unavailable }
      }
      try Task.checkCancellation()
    } catch {
      if attempted.withLock({ $0 }) {
        throw Self.partial
      }
      throw error
    }
    attempted.withLock { $0 = true }
  }

  /// A screen read can suspend while a different conversation takes over the same shell.
  /// Refresh the sheet recipient after the last asynchronous capture.
  func recheckRecipientAfterScreen() async throws {
    try await verifyRecipient?(false)
  }

  /// A permission update published after the screen read can still stop a synchronous PTY write.
  static func write(_ bytes: Data, to terminal: any InteractiveTerminal) throws {
    try write(bytes, using: terminal.input)
  }

  static func write(_ bytes: Data, using send: (Data) throws -> Void) throws {
    guard let current else { return try send(bytes) }
    try current.registry.unpromptedSessions.withLock { allowed in
      try Task.checkCancellation()
      guard allowed.contains(current.session) else { throw Self.unavailable }
      try send(bytes)
    }
  }

  static func requireClear(_ screen: String?, agent: String? = TerminalInputCheck.current?.agent) throws {
    guard let screen, screen.utf8.count < WireLimits.maxScreenBytes else { throw unavailable }
    let plain = stripCSI(screen)
    guard !ScreenDialog.blocksTerminalInput(plain) else { throw unavailable }
    if let agent, ["kimi", "kimi-code"].contains(agent.lowercased()), !ScreenDialog.takesKimiInput(plain) {
      throw unavailable
    }
  }

  /// Removes ANSI CSI sequences (`\x1b\[[0-?]*[ -/]*[@-~]`) without per-keystroke regex compilation, expanding
  /// Ghostty's CSI CUF (`ESC[nC`) blank-cell moves into spaces so screen prompts stay readable.
  static func stripCSI(_ screen: String) -> String {
    let bytes = Array(screen.utf8)
    guard bytes.contains(0x1B) else { return screen }
    var result: [UInt8] = []
    result.reserveCapacity(bytes.count)
    var index = 0
    while index < bytes.count {
      if bytes[index] == 0x1B, index + 1 < bytes.count, bytes[index + 1] == 0x5B {
        var cursor = index + 2
        var count = 0
        var hasDigits = false
        var digitsOnly = true
        while cursor < bytes.count, (0x30 ... 0x3F).contains(bytes[cursor]) {
          if (0x30 ... 0x39).contains(bytes[cursor]), digitsOnly {
            hasDigits = true
            count = min(count * 10 + Int(bytes[cursor] - 0x30), 64)
          } else {
            digitsOnly = false
          }
          cursor += 1
        }
        while cursor < bytes.count, (0x20 ... 0x2F).contains(bytes[cursor]) {
          digitsOnly = false
          cursor += 1
        }
        if cursor < bytes.count, (0x40 ... 0x7E).contains(bytes[cursor]) {
          if bytes[cursor] == 0x43, digitsOnly {
            let spaces = min(max(hasDigits ? count : 1, 1), 16)
            for _ in 0 ..< spaces {
              result.append(0x20)
            }
          }
          index = cursor + 1
          continue
        }
      }
      result.append(bytes[index])
      index += 1
    }
    return String(bytes: result, encoding: .utf8) ?? screen
  }

  static let unavailable = WireError(
    code: .refused,
    message: "Review the terminal on the Mac before typing.",
    noSessionInput: true
  )
  static let partial = WireError(
    code: .refused,
    message: "Input stopped. Check the draft on the Mac before retrying.",
    noSessionInput: false
  )
}
