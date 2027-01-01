import Foundation
import TamokProtocol

/// One write attempt. Never holds the text that was sent: only its size (docs/ARCHITECTURE.md, audit log).
public struct AuditEntry: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Equatable, Sendable {
    case startSession
    case resumeSession
    case cancelResumeClaim
    case sendText
    case takeSize, resize, releaseSize
    case sendKey
    case terminalInput
    case answerPermission
    /// `ClientFrame.requestTestPush`: one test notification to the requesting device (no session).
    case testPush
    /// The Esc of an interrupt-and-send (TAM-17); the text that follows is logged as `sendText`.
    case interrupt
    /// `ClientFrame.paste`: text without Enter (keys sheet).
    case paste
    /// `ClientFrame.liveDraft` (TAM-133): one live edit of the phone's draft, typed or refused. `byteCount` is the
    /// size of the typed text and `detail` the number of backspaces; never the text. Send is logged as `sendText`.
    case liveDraft
    case setModel
    /// `ClientFrame.scheduleModelSwitch` / `.cancelModelSwitch`: keeping or dropping a switch for the end of the turn.
    /// Types nothing; the commands it later types are logged as `setModel` with detail "… after turn".
    case scheduleModelSwitch, cancelModelSwitch
    /// `ClientFrame.commit` (TAM-23): `byteCount` is the message's size; the message and paths are not kept.
    case commit
    /// `ClientFrame.push` (TAM-23).
    case push
    /// Host settings from the phone (TAM-50); `sessionId` is empty, `detail` says what changed.
    /// `ClientFrame.updateSettings`: `detail` lists the keys (and boolean values; never the host name).
    case updateSettings
    /// Inbox layout edits record the operation and the name’s UTF-8 byte count.
    case updateGroups
    /// `ClientFrame.applyHooks` for an install or uninstall plan: `detail` lists the files' agents.
    case installHooks
    case uninstallHooks
    /// `ClientFrame.restartHost`.
    case restartHost
    /// `ClientFrame.revokeDevice`: `detail` is the revoked device's id.
    case revokeDevice
    /// `ClientFrame.installNjunis` (TAM-152): verified Njunis install/setup triggered by an explicit tap.
    case installNjunis
    /// `ClientFrame.uploadAttachment` (TAM-25), once per file: `detail` is its stored name and size, `byteCount`
    /// its size. Never its contents.
    case uploadAttachment
    /// `ClientFrame.parkSession` (TAM-138): `detail` is "parked" or the snooze's end time, or "archived" for
    /// `ClientFrame.archiveSession`. Never touches the agent.
    case parkSession
    case unparkSession
    /// `ClientFrame.renameSession`: `byteCount` is the sanitized title's UTF-8 size, `detail` is "renamed" or
    /// "cleared". Never stores the title text and never touches the agent.
    case renameSession
    /// `ClientFrame.closeSession`: explicitly closes a managed Rosta terminal; `detail` is "graceful" or "forced".
    case closeSession
    /// `ClientFrame.removeWorktree`: explicitly removes a cataloged non-main Git worktree; `detail` is "clean" or
    /// "force-dirty". Never logs file paths or contents.
    case removeWorktree
    /// `ClientFrame.storeAttachmentInRepository`: `detail` is the path relative to the session's folder, `byteCount`
    /// the file's size. Never its contents.
    case storeAttachmentInRepository
    /// Explicit `/v1/tunnels/tcp` loopback port-forward attempt (`TAM-245`): `detail` records target and peer.
    case portForward
    /// Automation rule create, update, toggle, or delete (`TAM-249`): `detail` records action and rule ID.
    case automationRule
    /// Automation isolated session launch attempt (`TAM-249`): `detail` records rule ID, trigger, repo, and branch.
    case automationLaunch
    /// Cross-host session handoff export (`POST /v1/handoff/export`): records repo, branch, and byte size only.
    case handoffExport
    /// Cross-host session handoff import (`POST /v1/handoff/import`): records repo, branch, and byte size only.
    case handoffImport
  }

  /// The `result` of an intent: recorded before the write's effect, followed by the outcome's entry.
  public static let requested = "requested"

  public var time: Date
  public var deviceId: String
  public var sessionId: String
  public var kind: Kind
  public var byteCount: Int
  /// "ok", "requested" (an intent, recorded before the write's effect), or a `WireErrorCode` raw value.
  public var result: String
  /// What a settings write changed (TAM-50). Never text a user typed into a session; omitted when nil.
  public var detail: String?

  public init(
    time: Date,
    deviceId: String,
    sessionId: String,
    kind: Kind,
    byteCount: Int,
    result: String,
    detail: String? = nil
  ) {
    self.time = time
    self.deviceId = deviceId
    self.sessionId = sessionId
    self.kind = kind
    self.byteCount = byteCount
    self.result = result
    self.detail = detail
  }
}

/// Append-only JSONL audit log of every write, `audit.jsonl` in the data directory (mode 0600).
///
/// A write that needs auditing records its intent (`result` "requested") before its effect and its outcome
/// after. An intent that cannot be stored stops the write before any input; an outcome that cannot be stored
/// leaves the intent without an outcome, which reads as an uncertain result.
public actor AuditLog {
  /// The refusal for a write whose intent could not be recorded: it did not run.
  public static let unavailable = WireError(
    code: .refused,
    message: "The host could not record this action in its audit log, so it did not run it.",
    noSessionInput: true
  )

  #if canImport(Darwin)
    // `recordIntent` waits for fsync(2), which a busy disk can stretch to seconds. Keep it off the cooperative pool.
    private let queue = DispatchSerialQueue(label: "tamok.audit", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor {
      queue.asUnownedSerialExecutor()
    }
  #endif

  public nonisolated let url: URL
  private let log: @Sendable (String) -> Void
  /// Outcomes that could not be stored since the host started.
  public private(set) var unrecordedOutcomes = 0

  public init(
    directory: URL,
    log: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
  ) {
    url = directory.appendingPathComponent("audit.jsonl")
    self.log = log
  }

  public func append(_ entry: AuditEntry) throws {
    try SecureFile.appendLine(WireCoding.wireEncoder().encode(entry), to: url)
  }

  /// Records, and syncs to disk, that `entry`'s write is about to run. Throws `unavailable` when it cannot.
  public func recordIntent(_ entry: AuditEntry) throws {
    var intent = entry
    intent.result = AuditEntry.requested
    do {
      try SecureFile.appendLine(WireCoding.wireEncoder().encode(intent), to: url, sync: true)
    } catch {
      log("tamok-host: the audit log is unavailable; a \(entry.kind.rawValue) write was refused")
      throw Self.unavailable
    }
  }

  /// Records a write's outcome. A failure cannot undo an effect that already ran, so it is reported on the
  /// host (never with the entry's fields) and the write's own result still goes to the client.
  public func recordOutcome(_ entry: AuditEntry) {
    do {
      try append(entry)
    } catch {
      unrecordedOutcomes += 1
      log("tamok-host: the audit log could not record the outcome of a \(entry.kind.rawValue) write")
    }
  }

  /// Waits, at most `limit`, until the records already queued on this log are written, so a stopping host never
  /// exits in the middle of a line (TAM-169). Blocks the calling thread; never call it from the cooperative pool.
  @discardableResult
  public nonisolated func settle(within limit: DispatchTimeInterval) -> Bool {
    let settled = DispatchSemaphore(value: 0)
    #if canImport(Darwin)
      queue.async { settled.signal() } // This actor's jobs run on `queue` in order, so this runs after them.
    #else
      Task {
        _ = await self.unrecordedOutcomes
        settled.signal()
      }
    #endif
    return settled.wait(timeout: .now() + limit) == .success
  }

  /// The entries without intents: one per write that reached an outcome.
  public func outcomes() -> [AuditEntry] {
    entries().filter { $0.result != AuditEntry.requested }
  }

  /// All entries, oldest first. Malformed lines are skipped.
  public func entries() -> [AuditEntry] {
    guard let data = try? Data(contentsOf: url) else { return [] }
    let decoder = WireCoding.decoder()
    return data.split(separator: 0x0A).compactMap { try? decoder.decode(AuditEntry.self, from: Data($0)) }
  }
}
