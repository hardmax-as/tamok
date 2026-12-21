import Foundation
import TamokProtocol

/// The phone's side of live typing (TAM-133, LiveDraft.swift): which draft and terminal the composer types into,
/// the next edit to send, and what the host has typed. The host keeps its own record and types only the difference
/// from it, so the phone may be wrong about `typed` after a lost answer without anything being typed twice.
///
/// One edit is in flight at a time; keystrokes typed meanwhile go out together in the next edit.
public nonisolated struct LiveDraftTracker: Equatable, Sendable, Codable {
  public enum Pause: Equatable, Sendable, Codable {
    /// The host typed nothing this time (a prompt is open, another device types). The next edit tries again.
    case waiting(String)
    /// The phone can no longer vouch for what this draft left in the terminal. The draft stays on the phone and
    /// Send delivers it as one message, as without live typing.
    case stopped(String)
  }

  public static let terminalChanged = "Terminal changed. Check the Mac’s input. Send submits your full draft."
  public static let unconfirmed = "Typing unconfirmed. Check the Mac’s input. Send submits your full draft."

  private struct Pending: Equatable, Sendable, Codable {
    let seq: UInt64
    let typed: String
  }

  public private(set) var id = UUID()
  public private(set) var instance: UUID?
  public private(set) var seq: UInt64 = 0
  /// What the input line holds from this draft, as far as the phone knows.
  public private(set) var typed = ""
  /// The host may have typed part of this draft: it confirmed an edit, or an edit's answer never came.
  public private(set) var mayHaveTyped = false
  public private(set) var pause: Pause?
  private var pending: Pending?

  public init() {}

  public var isStopped: Bool {
    if case .stopped = pause {
      true
    } else {
      false
    }
  }

  public var isInFlight: Bool {
    pending != nil
  }

  /// Whether the input line shows `text` as far as live typing can (it stops at a line break or an emoji).
  public func isCaughtUp(with text: String) -> Bool {
    pending == nil && LiveDraftText.edit(from: typed, toward: LiveDraftText.mirrored(text)).isEmpty
  }

  /// The next edit for `text` in terminal `instance`, or nil when the input line already shows it, an edit is in
  /// flight, or live typing stopped for this draft.
  public mutating func nextEdit(text: String, instance: UUID) -> LiveDraft? {
    guard pending == nil, !isStopped else { return nil }
    if let current = self.instance, current != instance {
      guard !mayHaveTyped else {
        pause = .stopped(Self.terminalChanged)
        return nil
      }
      self = LiveDraftTracker()
    }
    self.instance = instance
    let edit = LiveDraftText.edit(from: typed, toward: LiveDraftText.mirrored(text))
    guard !edit.isEmpty else { return nil }
    seq += 1
    pending = Pending(seq: seq, typed: LiveDraftText.applying(edit, to: typed))
    return LiveDraft(id: id, instance: instance, seq: seq, text: text)
  }

  /// The host typed `draft`.
  public mutating func confirm(_ draft: LiveDraft) {
    guard draft.id == id, let pending, pending.seq == draft.seq else { return }
    self.pending = nil
    typed = pending.typed
    mayHaveTyped = true
    pause = nil
  }

  /// `draft` failed with `error`.
  public mutating func fail(_ draft: LiveDraft, error: ConnectionError) {
    guard draft.id == id, let pending, pending.seq == draft.seq else { return }
    self.pending = nil
    switch error {
    case .notConnected, .invalidHostURL, .updateRequired:
      // Never sent. An edit that ends with `.unauthorized` was on its way when the host unpaired this device.
      break
    case let .server(wire) where wire.noSessionInput == true:
      switch wire.code {
      case .refused:
        pause = .waiting(wire.message)
      case .rateLimited:
        break
      case .stalePrompt where !mayHaveTyped:
        // A draft the host does not know or a replaced terminal, before anything was typed: start afresh.
        let instance = instance
        self = LiveDraftTracker()
        self.instance = instance
      default:
        pause = .stopped(wire.code == .stalePrompt ? Self.terminalChanged : wire.message)
      }
    case .server:
      // The host failed mid-write and forgot the draft.
      mayHaveTyped = true
      pause = .stopped(Self.unconfirmed)
    default:
      // The answer never came: the edit may have been typed. The host's own record decides the next edit.
      mayHaveTyped = true
      typed = pending.typed
    }
  }

  /// Live typing can no longer vouch for this draft (Send was refused because the host lost track of it).
  public mutating func stop(_ reason: String) {
    pending = nil
    pause = .stopped(reason)
  }

  /// The draft for Send: the next seq and the final text, in the terminal this draft was typed into.
  public mutating func submission(text: String, instance: UUID) -> LiveDraft {
    pending = nil
    seq += 1
    return LiveDraft(id: id, instance: self.instance ?? instance, seq: seq, text: text)
  }

  /// A pending edit may have reached the host before the app closed. Keep its identity and sequence.
  public mutating func resumeAfterRelaunch() {
    if let pending {
      typed = pending.typed
      mayHaveTyped = true
      self.pending = nil
    }
  }

  /// Send went through: the next edit starts a new draft.
  public mutating func reset() {
    self = LiveDraftTracker()
  }
}
