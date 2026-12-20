import Foundation
import TamokProtocol

/// The demo Mac's settings (TAM-50): toggles that stick for the session, a hook plan that "installs" Codex's
/// hooks, a restart that clears what was pending. Nothing leaves the phone.
extension DemoHost {
  func handleSettings(_ frame: ClientFrame) async {
    switch frame {
    case let .readLocalModels(requestId):
      await reply(requestId, .localModels(Self.demoLocalModels(at: Date())))
    case let .readSettings(requestId):
      await reply(requestId, .settings(settings))
    case let .updateSettings(requestId, changes):
      await update(requestId: requestId, changes: changes)
    case let .planHooks(requestId, action):
      let plan = DemoScript.hookPlan(action, settings: settings, now: Date())
      self.plan = plan
      await reply(requestId, .hookPlan(plan))
    case let .applyHooks(requestId, planId):
      guard let plan, plan.id == planId else {
        let error = WireError(code: .stalePrompt, message: "That plan expired. Review the changes again.")
        return await emit(.writeResult(requestId: requestId, error: error))
      }
      self.plan = nil
      for file in plan.files where file.change != .unchanged {
        setHookTool("\(file.agent)-hooks", installed: plan.action == .install)
      }
      await reply(requestId, .settings(settings))
    case let .restartHost(requestId):
      settings.restartPending = []
      await emit(.writeResult(requestId: requestId, error: nil))
    case let .revokeDevice(requestId, deviceId):
      settings.devices.removeAll { $0.id == deviceId && !$0.isThisDevice }
      await reply(requestId, .settings(settings))
    default:
      await handleExtendedSettings(frame)
    }
  }

  private func handleExtendedSettings(_ frame: ClientFrame) async {
    switch frame {
    case .searchAgentSessions, .deleteAgentSearchIndex:
      await handleSearch(frame)
    case .readWorktreeCleanup, .removeWorktree:
      await handleWorktreeCleanup(frame)
    case let .readNjunisInstallStatus(requestId):
      await readDemoNjunisStatus(requestId: requestId)
    case let .installNjunis(requestId):
      await installDemoNjunis(requestId: requestId)
    default:
      break
    }
  }

  private func readDemoNjunisStatus(requestId: String) async {
    let connected = settings.njunisEnabled
    let progress = NjunisInstallProgress(
      phase: connected ? .connected : .idle,
      appInstalled: connected,
      daemonReachable: connected,
      claudeHooksInstalled: connected,
      integrationEnabled: connected,
      version: connected ? "1.5.0" : nil,
      message: connected ? "Njunis is connected." : "Not installed on this Mac.",
      updatedAt: Date()
    )
    await reply(requestId, .njunisInstallProgress(progress))
  }

  private func installDemoNjunis(requestId: String) async {
    let now = Date()
    let connected = NjunisInstallProgress(
      phase: .connected,
      appInstalled: true,
      daemonReachable: true,
      claudeHooksInstalled: true,
      integrationEnabled: true,
      version: "1.5.0",
      message: "Njunis is installed and connected.",
      updatedAt: now
    )
    settings.njunisEnabled = true
    if let index = settings.tools.firstIndex(where: { $0.id == "njunis" }) {
      settings.tools[index].state = .connected
      settings.tools[index].hint = nil
    }
    await emit(.njunisInstallProgress(connected))
    await emit(.settings(settings))
    await emit(.writeResult(requestId: requestId, error: nil))
  }

  static let njunisAtStart = false

  private func update(requestId: String, changes: [SettingChange]) async {
    var copy = settings
    guard changes.allSatisfy({ copy.apply($0) }) else {
      let error = WireError(code: .notSupported, message: "The phone may not change that")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    if changes.contains(where: { $0.key == HostSettingKey.njunisEnabled }) {
      copy.restartPending = copy.njunisEnabled == Self.njunisAtStart ? [] : [HostSettingKey.njunisEnabled]
    }
    settings = copy
    await reply(requestId, .settings(settings))
  }

  private func reply(_ requestId: String, _ frame: ServerFrame) async {
    await emit(frame)
    await emit(.writeResult(requestId: requestId, error: nil))
  }

  private func setHookTool(_ id: String, installed: Bool) {
    guard let index = settings.tools.firstIndex(where: { $0.id == id }) else { return }
    settings.tools[index].state = installed ? .connected : .available
    settings.tools[index].hint = installed ? nil : "Add Tamok's hooks so prompts reach the phone at once."
  }
}

nonisolated extension DemoScript {
  /// A Mac with Tailscale and gh, no OpenCode, Claude Code's hooks in place, Codex's missing, two multiplexers
  /// running, tmux installed, kitty waiting for remote control, and no Njunis.
  static func hostSettings(at now: Date) -> HostSettings {
    HostSettings(
      hostName: "Demo host",
      pushEnabled: true,
      pushDone: false,
      pushPreview: true,
      pushLimits: false,
      njunisEnabled: DemoHost.njunisAtStart,
      pushCI: true,
      githubLookups: true,
      githubLookupsUndecided: false,
      canRestart: true,
      tools: demoTools(),
      devices: [
        PairedDeviceInfo(id: "demo-device", name: "This iPhone", pairedAt: now, hasPush: true, isThisDevice: true),
        PairedDeviceInfo(
          id: "demo-ipad", name: "iPad", pairedAt: now.addingTimeInterval(-86400 * 12), hasPush: false,
          isThisDevice: false
        ),
      ],
      asOf: now,
      attachmentRetentionDays: HostSettingKey.defaultAttachmentRetentionDays,
      machine: [
        DetectedTool(id: "tailscale", name: "Tailscale", kind: .network, state: .connected),
        DetectedTool(id: "gh", name: "GitHub CLI", kind: .developerTool, state: .connected),
        DetectedTool(
          id: "opencode", name: "OpenCode", kind: .agent, state: .notInstalled,
          hint: "Not found on this Mac. Install OpenCode to start it from the phone."
        ),
      ],
      keepAwakeMode: .off,
      notificationPreferences: .default,
      njunisInstallSupported: true
    )
  }

  private static func demoTools() -> [DetectedTool] {
    [
      DetectedTool(id: "claude-hooks", name: "Claude Code", kind: .agentHooks, state: .connected),
      DetectedTool(
        id: "codex-hooks", name: "Codex", kind: .agentHooks, state: .available,
        hint: "Add Tamok's hooks so prompts reach the phone at once."
      ),
      DetectedTool(id: "zmx", name: "zmx", kind: .terminal, state: .connected),
      DetectedTool(id: "herdr", name: "herdr", kind: .terminal, state: .connected),
      DetectedTool(
        id: "tmux", name: "tmux", kind: .terminal, state: .available, hint: "Start tmux and Tamok picks it up."
      ),
      DetectedTool(
        id: "kitty", name: "kitty", kind: .terminal, state: .needsOptIn,
        hint: "Turn on allow_remote_control in kitty.conf."
      ),
      DetectedTool(
        id: "njunis", name: "Njunis", kind: .integration, state: .notInstalled, hint: "See what your agents earn."
      ),
    ]
  }

  /// The plan for the demo's hooks: Codex's file is created on install; Claude's is rewritten on uninstall.
  static func hookPlan(_ action: HookPlan.Action, settings: HostSettings, now: Date) -> HookPlan {
    let installed = { (id: String) in settings.tools.first { $0.id == id }?.state == .connected }
    let claudeEvents = ["PermissionRequest", "Notification", "Stop", "StopFailure", "PreToolUse", "PostToolUse"]
    let codexEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop"]
    func file(_ agent: String, _ path: String, _ events: [String], exists: Bool) -> HookFileChange {
      let has = installed("\(agent)-hooks")
      switch action {
      case .install where has, .uninstall where !has:
        return HookFileChange(agent: agent, path: path, change: .unchanged)
      case .install:
        return HookFileChange(
          agent: agent, path: path, change: exists ? .modify : .create, eventsAdded: events,
          backupPath: exists ? path + ".tamok-backup-20261128-120000" : nil
        )
      case .uninstall:
        return HookFileChange(
          agent: agent, path: path, change: .modify, eventsRemoved: events,
          backupPath: path + ".tamok-backup-20261128-120000"
        )
      }
    }
    return HookPlan(
      id: UUID().uuidString.lowercased(),
      action: action,
      files: [
        file("claude", "~/.claude/settings.json", claudeEvents, exists: true),
        file("codex", "~/.codex/hooks.json", codexEvents, exists: false),
      ],
      expiresAt: now.addingTimeInterval(300)
    )
  }
}
