import Foundation
import TamokProtocol

/// What the host typed for each session's live draft (TAM-133), so every edit types only the difference and a
/// resent or reordered edit cannot type anything twice. In memory only: the text is never logged or written to
/// disk, and a restarted host knows no drafts (the phone then refuses to paste a typed draft a second time).
///
/// One draft per session. A session reserved by one edit refuses a second until the first finishes, so two
/// connections of the same device cannot interleave keystrokes.
actor LiveDraftStore {
  struct Entry: Equatable {
    let device: String
    let draft: UUID
    let instance: UUID
    var seq: UInt64
    /// The text this draft put in the input line (`LiveDraftText.mirrored` form).
    var typed: String
    var lastUsed: ContinuousClock.Instant
  }

  /// One admitted edit: what to type and what the input line holds afterwards.
  struct Plan: Equatable {
    let edit: LiveDraftEdit
    let typed: String
  }

  enum Outcome {
    /// The edit reached the terminal.
    case typed
    /// Nothing reached the terminal; the edit's seq is used up.
    case refused
    /// The source failed mid-write: the host can no longer vouch for the input line and forgets the draft.
    case uncertain
  }

  static let idleLifetime: Duration = .seconds(12 * 60 * 60)
  /// Another device's draft with text in the input line blocks this session while it was used this recently.
  static let otherDeviceQuiet: Duration = .seconds(60)
  static let maxEntries = 256

  private var entries: [String: Entry] = [:]
  /// A session being typed into, by one edit (`plan`) or one Send (`plan` nil).
  private struct Reservation {
    let device: String
    let draft: UUID
    let seq: UInt64
    let plan: Plan?
  }

  private var reserved: [String: Reservation] = [:]
  private var limiter: RateLimiter

  /// At most 20 edits per 2 seconds per device and session: well above typing speed, since the phone sends one
  /// edit at a time and folds keystrokes typed meanwhile into the next.
  init(limiter: RateLimiter = RateLimiter(limit: 20, window: .seconds(2))) {
    self.limiter = limiter
  }

  func entry(session: String) -> Entry? {
    entries[session]
  }

  /// Admits one edit and reserves the session until `finish`.
  func begin(
    _ draft: LiveDraft, device: String, session: String, now: ContinuousClock.Instant = .now
  ) throws -> Plan {
    prune(now: now)
    guard reserved[session] == nil, limiter.allow(device + "\u{0}" + session, at: now) else {
      throw LiveDraftRefusal.rateLimited
    }
    let base: String
    if let entry = entries[session], entry.device == device, entry.draft == draft.id {
      guard entry.instance == draft.instance, draft.seq > entry.seq else { throw LiveDraftRefusal.stale }
      base = entry.typed
    } else {
      if let entry = entries[session], entry.device != device, !entry.typed.isEmpty,
         now - entry.lastUsed < Self.otherDeviceQuiet
      {
        throw LiveDraftRefusal.otherDevice
      }
      // A draft starts with its first edit. A later edit of an unknown draft may follow text typed before a
      // restart; typing it from scratch would duplicate that text.
      guard draft.seq == 1 else { throw LiveDraftRefusal.unknownDraft }
      base = ""
    }
    let edit = LiveDraftText.edit(from: base, toward: LiveDraftText.mirrored(draft.text))
    let plan = Plan(edit: edit, typed: LiveDraftText.applying(edit, to: base))
    reserved[session] = Reservation(device: device, draft: draft.id, seq: draft.seq, plan: plan)
    return plan
  }

  func finish(session: String, draft: LiveDraft, outcome: Outcome, now: ContinuousClock.Instant = .now) {
    guard let reservation = reserved.removeValue(forKey: session), reservation.draft == draft.id,
          let plan = reservation.plan
    else { return }
    switch outcome {
    case .typed, .refused:
      let previous = entries[session].flatMap { $0.device == reservation.device && $0.draft == draft.id ? $0 : nil }
      entries[session] = Entry(
        device: reservation.device,
        draft: draft.id,
        instance: draft.instance,
        seq: reservation.seq,
        typed: outcome == .typed ? plan.typed : previous?.typed ?? "",
        lastUsed: now
      )
    case .uncertain:
      entries.removeValue(forKey: session)
    }
  }

  /// Send for `draft`: reserves the session and returns what this draft typed into the input line, or nil when the
  /// host typed nothing for it (another device's draft, a forgotten one, or none).
  func beginSubmit(_ draft: LiveDraft, device: String, session: String, now: ContinuousClock.Instant = .now) throws
    -> String?
  {
    prune(now: now)
    guard reserved[session] == nil else { throw LiveDraftRefusal.rateLimited }
    reserved[session] = Reservation(device: device, draft: draft.id, seq: draft.seq, plan: nil)
    guard let entry = entries[session], entry.device == device, entry.draft == draft.id,
          entry.instance == draft.instance
    else { return nil }
    return entry.typed
  }

  /// Ends a Send. `remaining` is what this draft still has in the input line; nil forgets the draft (delivered,
  /// or the host can no longer vouch for it).
  func endSubmit(session: String, draft: LiveDraft, remaining: String?, now: ContinuousClock.Instant = .now) {
    guard let reservation = reserved[session], reservation.draft == draft.id, reservation.plan == nil else { return }
    reserved.removeValue(forKey: session)
    let ours = entries[session].map { $0.device == reservation.device && $0.draft == draft.id } ?? false
    if let remaining {
      guard ours || !remaining.isEmpty else { return }
      entries[session] = Entry(
        device: reservation.device, draft: draft.id, instance: draft.instance, seq: max(draft.seq, 1),
        typed: remaining, lastUsed: now
      )
    } else if ours {
      entries.removeValue(forKey: session)
    }
  }

  /// Forgets every draft of a revoked device.
  func forget(device: String) {
    entries = entries.filter { $0.value.device != device }
  }

  private func prune(now: ContinuousClock.Instant) {
    entries = entries.filter { now - $0.value.lastUsed < Self.idleLifetime }
    while entries.count > Self.maxEntries, let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
      entries.removeValue(forKey: oldest.key)
    }
  }
}
