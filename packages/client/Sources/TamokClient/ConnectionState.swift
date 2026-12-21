import Foundation
import TamokProtocol

/// Errors at the client boundary (docs/STACK.md: typed throws only here, one closed enum).
/// Messages never contain session text; they name the cause so the UI can offer a fix.
public nonisolated enum ConnectionError: Error, Equatable, Sendable {
  /// No live connection; writes are refused rather than queued (no background typing).
  case notConnected
  case invalidHostURL
  /// The host refused the device token. The user must pair again.
  case unauthorized
  /// The socket closed, or the host stopped answering.
  case closed
  /// The host did not answer a request in time. The write may or may not have happened.
  case timeout
  case transport(String)
  /// A frame the app cannot decode. The connection skips it.
  case undecodableFrame
  case frameTooLarge
  /// A transcript frame for this session that the app could not read at all (TAM-179). The connection shows
  /// the error in that chat and asks for the transcript again.
  case damagedTranscript(sessionId: String)
  /// The app must be updated before it writes again (`WriteGate`). Nothing was sent.
  case updateRequired
  /// The host answered a write with an error.
  case server(WireError)

  /// Only failures known to precede terminal input are safe to offer as another send. In particular,
  /// an adapter error may follow a partial paste or the Escape in an interrupt-and-send.
  public var mayHaveWrittenToSession: Bool {
    switch self {
    case .notConnected, .invalidHostURL, .updateRequired: false
    case let .server(error) where error.noSessionInput != nil:
      // The host recorded whether any step of this request reached the terminal.
      error.noSessionInput == false
    case let .server(error):
      switch error.code {
      case .refused: error.noSessionInput != true
      case .rateLimited, .tooLarge, .unauthorized, .notPaired, .unsupportedVersion: false
      default: true
      }
    default: true
    }
  }

  /// One line for the UI.
  public var message: String {
    switch self {
    case .notConnected: "Not connected to the host."
    case .invalidHostURL: "That host address is not valid."
    case .unauthorized: "The host no longer accepts this device. Pair again."
    case .closed: "The connection to the host closed."
    case .timeout: "The host did not confirm in time. Check the session before retrying."
    case let .transport(reason): "Connection problem: \(reason)"
    case .undecodableFrame: "The host sent something this app version does not understand."
    case .frameTooLarge: "The host sent a message that is too large."
    case .damagedTranscript: "Part of this conversation could not be read."
    case .updateRequired: WriteGate.refusal
    case let .server(error): Self.describe(error)
    }
  }

  static func describe(_ error: WireError) -> String {
    switch error.code {
    case .stalePrompt: "This prompt was already answered or has changed on the Mac."
    case .unknownSession: "The session is gone."
    case .notSupported: "This session does not support that action."
    case .unauthorized, .notPaired: "The host no longer accepts this device. Pair again."
    case .rateLimited: "Too many requests. Wait a moment."
    case .tooLarge: "The text is too long to send."
    case .unsupportedVersion: "The host runs a different protocol version. Update the app or the host."
    case .adapterFailed: "The host could not deliver it to the terminal."
    // The host's sentence says what to do (TAM-23: conflicts, nothing ticked, the default branch).
    case .refused,
         .needsConfirmation: error.message.isEmpty ? "The host refused that." : String(error.message.prefix(300))
    }
  }
}

/// What the connection banner shows: "Live", "Reconnecting…", "Offline since …".
public nonisolated enum ConnectionState: Equatable, Sendable {
  /// No host configured, or the connection was stopped.
  case idle
  case connecting
  case live
  /// Recent failure; retrying with backoff.
  case reconnecting(since: Date, attempt: Int)
  /// Several attempts failed. Keeps retrying, but the data on screen is stale.
  case offline(since: Date, reason: String)
  /// The host refused the token. No retries until the user pairs again.
  case unauthorized

  public var isLive: Bool {
    self == .live
  }

  /// When the data on screen stopped being live, if it has.
  public var staleSince: Date? {
    switch self {
    case let .reconnecting(since, _), let .offline(since, _): since
    case .idle, .connecting, .live, .unauthorized: nil
    }
  }
}

/// A write the user tapped that the host has not confirmed yet.
public nonisolated struct PendingWrite: Equatable, Identifiable, Sendable {
  public enum Kind: Equatable, Sendable {
    case text
    case key(TerminalKey)
    case answer(permissionId: String)
    /// The stop button: Esc, wait, then the text (TAM-17).
    case interruptAndSend
    /// Keys sheet → Paste (TAM-33).
    case paste
    /// Send now on a queued message (TAM-184): the agent's send-now key, no text.
    case sendQueuedNow
    case setModel
  }

  public var id: String
  public var sessionId: String
  public var kind: Kind
  public var startedAt: Date

  public init(id: String, sessionId: String, kind: Kind, startedAt: Date) {
    self.id = id
    self.sessionId = sessionId
    self.kind = kind
    self.startedAt = startedAt
  }
}
