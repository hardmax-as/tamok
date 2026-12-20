import Foundation
import TamokProtocol

/// A source that can type a phone draft into a terminal's input line (TAM-133, LiveDraft.swift).
///
/// The registry has already checked the merged session (`SessionRegistry.liveDraftTarget`). The source checks
/// again, immediately before it writes, what only it can see: that the terminal is still the same incarnation and
/// that no dialog or menu is on its screen. When in doubt it throws a `LiveDraftRefusal` and types nothing.
public protocol LiveDraftSource: SessionSource {
  /// Types `edit` (backspaces, then plain text) into the input line. With `enter`, presses Enter after the
  /// source's usual pause, which only Send asks for.
  func typeLiveDraft(_ edit: LiveDraftEdit, enter: Bool, sessionID: String, instance: UUID) async throws
}

/// The agents whose input line live typing understands: one backspace removes one typed BMP character, and typed
/// text without Enter never submits. Plain shells and other programs keep the draft on the phone until Send.
public enum LiveDraftAgents {
  public static func supports(_ agent: String) -> Bool {
    agent == AgentKind.claude.rawValue || agent == AgentKind.codex.rawValue
  }
}

/// A completed step in a composer request whose later step failed. The receipt can name the input without
/// storing draft contents. Nested steps preserve both facts, for example Escape followed by editing keys.
enum DeliveredInput: String {
  case escape = "Escape was sent."
  case edit = "Draft editing keys were sent."

  func followedByFailure(_ error: any Error) -> WireError {
    let next = (error as? WireError).flatMap { $0.noSessionInput == false ? $0.message : nil }
    return WireError(
      code: .refused, message: rawValue + " " + (next ?? "Check the session before sending again."),
      noSessionInput: false
    )
  }
}

/// Why a live edit or a live Send typed nothing. Every refusal carries `noSessionInput`.
public enum LiveDraftRefusal {
  /// A prompt, dialog or menu is open, the agent is between turns in a way typed text could answer, or the host
  /// is switching the session's model. The phone keeps the draft and types again on the next edit.
  public static let waiting = refused("The agent is waiting for an answer. Live typing resumes after it.")
  public static let otherDevice = refused("Another device is typing in this session.")
  /// The session no longer offers live typing (its agent exited, or the source cannot type).
  public static let unsupported = WireError(
    code: .notSupported, message: "This session does not take live typing.", noSessionInput: true
  )
  /// The session's terminal was replaced, or the edit is older than one the host already typed.
  public static let stale = WireError(
    code: .stalePrompt, message: "The terminal or the draft changed.", noSessionInput: true
  )
  /// An edit of a draft the host does not know (restarted host, or a later edit of a draft it forgot).
  public static let unknownDraft = WireError(
    code: .stalePrompt, message: "Tamok lost track of this draft.", noSessionInput: true
  )
  /// Send for a draft the phone saw typed, which the host no longer knows: pasting it again could duplicate it.
  public static let lostTrack = WireError(
    code: .stalePrompt,
    message: "Tamok lost track of the text it typed in the terminal. Check the input line on the Mac, "
      + "then send again.",
    noSessionInput: true
  )
  /// The edit would type something live typing never types: a line break, tab or other control character, text
  /// outside the composer grammar, or more than one edit may hold. Checked at the source, so no path skips it.
  public static let notTypeable = WireError(
    code: .notSupported, message: "Live typing does not type that text.", noSessionInput: true
  )
  public static let rateLimited = WireError(
    code: .rateLimited, message: "Live typing is going faster than the host types.", noSessionInput: true
  )

  private static func refused(_ message: String) -> WireError {
    WireError(code: .refused, message: message, noSessionInput: true)
  }
}

/// The terminal input for one live edit, checked where it is written whatever the caller computed: the typed text
/// must be live-typeable (`LiveDraftText.isTypeable` for every character, so no line break, tab, escape or other
/// control) and inside the composer grammar (`TerminalText.isPasteable`), and the edit within the live draft limits.
/// Each backspace is one DEL, an intentional key as `TerminalText.bytes(for:)` keys are.
enum LiveDraftInput {
  static func bytes(for edit: LiveDraftEdit) throws -> String {
    guard edit.deleteCount >= 0, edit.deleteCount <= LiveDraftText.maxMirroredCharacters,
          edit.insert.unicodeScalars.count <= LiveDraftText.maxInsertCharacters,
          LiveDraftText.isFullyMirrored(edit.insert), TerminalText.isPasteable(edit.insert)
    else { throw LiveDraftRefusal.notTypeable }
    return LiveDraftText.bytes(for: edit)
  }
}
