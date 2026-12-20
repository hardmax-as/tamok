import Foundation
import TamokProtocol

// MARK: - Host settings from the phone (TAM-50)

extension ClientConnection {
  /// The write gate's key for settings writes: rate-limited together, apart from every session.
  static let settingsGateKey = "host-settings"

  /// Reads answer `settings` or `hookPlan` and then one `writeResult`. Writes go through `write(…)`: the
  /// idempotency key, the rate limit, a paired-device check, an audit intent and outcome, and one `writeResult`.
  func handleSettings(_ frame: ClientFrame) async {
    guard let settings = server.settings else {
      if let requestId = frame.settingsRequestId {
        let error = WireError(code: .notSupported, message: "This host cannot change its settings from the phone")
        outbox.yield(.writeResult(requestId: String(requestId.prefix(128)), error: error))
      }
      return
    }
    switch frame {
    case let .readSettings(requestId):
      await read(requestId: requestId) {
        await self.outbox.yield(.settings(settings.snapshot(deviceId: self.deviceId)))
      }
    case let .planHooks(requestId, action):
      await read(requestId: requestId) {
        try await self.outbox.yield(.hookPlan(settings.plan(action)))
      }
    case let .updateSettings(requestId, changes):
      await settingsWrite(requestId, .updateSettings, detail: Self.auditDetail(changes)) {
        try await settings.update(changes)
      }
    case let .applyHooks(requestId, planId):
      await applyHooks(requestId: requestId, planId: String(planId.prefix(128)), settings: settings)
    case let .restartHost(requestId):
      await restartHost(requestId: requestId, settings: settings)
    case let .revokeDevice(requestId, deviceId):
      let target = String(deviceId.prefix(128))
      await settingsWrite(requestId, .revokeDevice, detail: target) {
        guard try await settings.revoke(deviceId: target) else {
          throw WireError(code: .notSupported, message: "No such device")
        }
        await self.server.liveDrafts.forget(device: target)
      }
    default:
      await handleNjunisSettings(frame, settings: settings)
    }
  }

  private func handleNjunisSettings(_ frame: ClientFrame, settings: HostSettingsService) async {
    switch frame {
    case let .readNjunisInstallStatus(requestId):
      await readNjunisInstallStatus(requestId: requestId, settings: settings)
    case let .installNjunis(requestId):
      await installNjunis(requestId: requestId, settings: settings)
    default:
      break
    }
  }

  /// Restarts the host's own service. Only an admitted request schedules it, once per host run, and the
  /// restart waits long enough for the queued reply to reach the phone first.
  private func restartHost(requestId: String, settings: HostSettingsService) async {
    await settingsWrite(requestId, .restartHost, detail: nil, sendSettings: false) {
      try await settings.scheduleRestart(requestedBy: self.deviceId)
    }
  }

  private func readNjunisInstallStatus(requestId: String, settings: HostSettingsService) async {
    await read(requestId: requestId) {
      guard let installer = settings.environment.njunisInstaller else {
        throw WireError(code: .notSupported, message: "This host does not support installing Njunis.")
      }
      let progress = await installer.currentStatus()
      self.outbox.yield(.njunisInstallProgress(progress))
      if progress.phase == .connected {
        await self.outbox.yield(.settings(settings.snapshot(deviceId: self.deviceId)))
      }
    }
  }

  /// Starts verified Njunis installation or setup on this Mac (TAM-152). Emits initial progress before
  /// `writeResult`, then streams subsequent transitions on this connection while it stays open.
  private func installNjunis(requestId: String, settings: HostSettingsService) async {
    await settingsWrite(requestId, .installNjunis, detail: "njunis", sendSettings: false) {
      guard let installer = settings.environment.njunisInstaller else {
        throw WireError(code: .notSupported, message: "This host does not support installing Njunis.")
      }
      let outbox = self.outbox
      let deviceId = self.deviceId
      _ = await installer.startInstall { progress in
        outbox.yield(.njunisInstallProgress(progress))
        if progress.phase == .connected {
          await outbox.yield(.settings(settings.snapshot(deviceId: deviceId)))
        }
      }
    }
  }

  /// A read with a reply frame: never rate-limited or audited, but still only for a paired device.
  private func read(requestId: String, perform: () async throws -> Void) async {
    let requestId = String(requestId.prefix(128))
    var result: WireError?
    do {
      guard await server.devices.contains(id: deviceId) else {
        throw WireError(code: .unauthorized, message: "This device was unpaired")
      }
      try await perform()
    } catch {
      result = Self.settingsError(error)
    }
    outbox.yield(.writeResult(requestId: requestId, error: result))
  }

  /// A settings write: audited like a session write, then the fresh settings before the `writeResult`.
  private func settingsWrite(
    _ requestId: String,
    _ kind: AuditEntry.Kind,
    detail: String?,
    sendSettings: Bool = true,
    perform: @escaping () async throws -> Void
  ) async {
    await write(requestId: requestId, sessionId: Self.settingsGateKey, kind: kind, byteCount: 0, detail: detail) {
      do {
        try await perform()
      } catch {
        throw Self.settingsError(error)
      }
      if sendSettings, let settings = self.server.settings {
        await self.outbox.yield(.settings(settings.snapshot(deviceId: self.deviceId)))
      }
    }
  }

  private func applyHooks(requestId: String, planId: String, settings: HostSettingsService) async {
    // The plan's action decides the audit kind; an unknown plan is audited as an install attempt.
    let plan = await settings.pendingPlan(planId: planId)
    let agents = plan?.files.filter { $0.change != .unchanged }.map(\.agent).joined(separator: ",")
    let kind: AuditEntry.Kind = plan?.action == .uninstall ? .uninstallHooks : .installHooks
    await settingsWrite(requestId, kind, detail: agents.map { $0.isEmpty ? "nothing" : $0 } ?? "unknown plan") {
      try await settings.apply(planId: planId)
    }
  }

  /// Keys and boolean values only: the host name a user typed is not logged.
  static func auditDetail(_ changes: [SettingChange]) -> String {
    changes.prefix(12).map { change in
      let key = String(change.key.prefix(32))
      if case let .bool(flag) = change.value {
        return "\(key)=\(flag)"
      }
      return key
    }.joined(separator: ",")
  }

  static func settingsError(_ error: any Error) -> WireError {
    switch error {
    case let error as WireError: error
    case let refusal as HostSettingsFile.Refusal: WireError(code: .notSupported, message: refusal.message)
    case HookInstallError.tooLarge: WireError(code: .tooLarge, message: "A hooks file on the Mac is too large")
    case HookInstallError.notAnObject, HookInstallError.unreadable:
      WireError(code: .adapterFailed, message: "A hooks file on the Mac could not be read. Check it there.")
    default: WireError(code: .adapterFailed, message: "The host could not save that")
    }
  }
}

extension ClientFrame {
  /// The request id of a settings frame.
  var settingsRequestId: String? {
    switch self {
    case let .readSettings(id), let .updateSettings(id, _), let .planHooks(id, _), let .applyHooks(id, _),
         let .restartHost(id), let .revokeDevice(id, _),
         let .readNjunisInstallStatus(id), let .installNjunis(id):
      id
    default:
      nil
    }
  }
}
