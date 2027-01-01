import Foundation
import TamokProtocol

/// A model and effort plan the user chose to apply when the agent's turn ends (`ClientFrame.scheduleModelSwitch`).
/// Bound to the agent, conversation and terminal the user saw: anything else and it is dropped, never retargeted.
struct ModelScheduleEntry: Sendable {
  var switchState: ScheduledModelSwitch
  let agent: String
  let conversation: String?
  let terminal: UUID?
  /// The device whose tap chose it; the commands are audited as that device's and need it still paired.
  let deviceId: String
  var finishedAt: Date?
  /// After a "not yet" refusal, the next try waits until then.
  var notBefore: Date?

  /// The same agent, conversation and terminal the user saw. Required before anything is typed.
  func matches(_ session: SessionSummary) -> Bool {
    session.agent == agent && (conversation == nil || session.agentSessionID == conversation)
      && (terminal == nil || session.terminalInstance == terminal)
  }

  /// Known to be something else now. A conversation id that is briefly unknown (a restart) waits instead.
  func isReplaced(in session: SessionSummary) -> Bool {
    session.agent != agent || (terminal != nil && session.terminalInstance != terminal)
      || (conversation != nil && session.agentSessionID != nil && session.agentSessionID != conversation)
  }
}

typealias ModelScheduleRunner = @Sendable (_ sessionId: String, _ entry: ModelScheduleEntry) async -> Void

/// The registry's kept switches and who types them (`HostServer.startModelSchedules`).
struct ModelSchedules {
  var entries: [String: ModelScheduleEntry] = [:]
  var runner: ModelScheduleRunner?
}

extension SessionRegistry {
  /// How long an applied or dropped switch stays on the session for the phone to show.
  static let modelScheduleOutcomeLifetime: TimeInterval = 10 * 60

  func setModelScheduleRunner(_ runner: @escaping ModelScheduleRunner) {
    modelSchedules.runner = runner
  }

  /// Keeps `plan` for `id`, replacing a waiting one. Nothing is typed here.
  func scheduleModelSwitch(_ id: String, plan: ModelSwitchPlan, deviceId: String) async throws {
    guard let session = merged[id] else { throw SourceError.unknownSession(id) }
    guard session.capabilities.contains(.scheduleModelSwitch) else {
      throw WireError(code: .notSupported, message: "This session cannot keep a switch for the end of the turn.")
    }
    guard !plan.isEmpty else {
      throw WireError(code: .refused, message: "Choose a model, an effort or both.")
    }
    for change in plan.changes {
      _ = try ModelCommand.text(agent: session.agent, change: change)
    }
    guard modelSchedules.entries[id]?.switchState.status != .applying, modelPending[id] == nil,
          !modelBusy.contains(id)
    else {
      throw WireError(
        code: .refused,
        message: "The previous switch is still being applied or confirmed. Check the terminal, then try again."
      )
    }
    let current = now()
    modelSchedules.entries[id] = ModelScheduleEntry(
      switchState: ScheduledModelSwitch(
        plan: plan, scheduledAt: current, expiresAt: current.addingTimeInterval(ScheduledModelSwitch.lifetime),
        status: .waiting
      ),
      agent: session.agent, conversation: session.agentSessionID, terminal: session.terminalInstance,
      deviceId: deviceId
    )
    await recompute()
  }

  /// Drops a waiting switch, or clears the outcome of a finished one. One being typed can no longer be cancelled.
  func cancelModelSwitch(_ id: String) async throws {
    guard let entry = modelSchedules.entries[id] else { return }
    guard entry.switchState.status != .applying else {
      throw WireError(code: .refused, message: "The switch is being typed now and can no longer be cancelled.")
    }
    modelSchedules.entries[id] = nil
    await recompute()
  }

  /// The turn looked over, but the fresh read or the screen said not yet: wait again, and try a little later.
  func retryModelSchedule(_ id: String) async {
    guard var entry = modelSchedules.entries[id], entry.switchState.status == .applying else { return }
    entry.switchState.status = .waiting
    entry.notBefore = now().addingTimeInterval(Self.modelScheduleRetryDelay)
    modelSchedules.entries[id] = entry
    await recompute()
  }

  static let modelScheduleRetryDelay: TimeInterval = 2

  func finishModelSchedule(_ id: String, status: ScheduledModelSwitch.Status, message: String?) async {
    guard var entry = modelSchedules.entries[id], entry.switchState.status == .applying else { return }
    entry.switchState.status = status
    entry.switchState.message = message.map { String($0.prefix(ScheduledModelSwitch.maxMessageCharacters)) }
    entry.finishedAt = now()
    modelSchedules.entries[id] = entry
    await recompute()
  }

  /// After `.switchModel` is decided: drops what no longer matches or expired, starts what may run now, and shows the
  /// state on the session. A kept switch starts only when the host would accept the same switch from a tap.
  func decorateModelSchedules(_ sessions: inout [String: SessionSummary]) {
    let current = now()
    for (id, var entry) in modelSchedules.entries {
      guard var session = sessions[id] else {
        // A row can miss one discovery; a switch being typed stays until its runner reports.
        if entry.switchState.status != .applying {
          modelSchedules.entries[id] = nil
        }
        continue
      }
      if let finished = entry.finishedAt {
        if current.timeIntervalSince(finished) > Self.modelScheduleOutcomeLifetime {
          modelSchedules.entries[id] = nil
          continue
        }
      } else if entry.switchState.status == .waiting {
        if entry.isReplaced(in: session) {
          entry.drop("The agent or conversation in this terminal changed, so nothing was typed.", at: current)
        } else if current >= entry.switchState.expiresAt {
          entry.drop("The turn did not end within 15 minutes, so nothing was typed.", at: current)
        } else if entry.matches(session), session.capabilities.contains(.switchModel), modelPending[id] == nil,
                  entry.notBefore.map({ current >= $0 }) != false,
                  !modelBusy.contains(id), let runner = modelSchedules.runner
        {
          entry.switchState.status = .applying
          let started = entry
          Task { await runner(id, started) }
        }
      }
      modelSchedules.entries[id] = entry
      if session.model == nil {
        session.model = SessionModel()
      }
      session.model?.scheduled = entry.switchState
      sessions[id] = session
    }
  }
}

private extension ModelScheduleEntry {
  mutating func drop(_ message: String, at date: Date) {
    switchState.status = .dropped
    switchState.message = message
    finishedAt = date
  }
}
