import Foundation
import TamokProtocol

/// Hook install and uninstall from the phone (TAM-50): a dry run first, applied only by its id on a second
/// tap, refused once expired or when a file changed since. Backups and atomic writes as `tamok-host hooks`.
extension HostSettingsService {
  /// A dry run of installing or removing Tamok's hooks in every agent found in the home directory.
  public func plan(_ action: HookPlan.Action) throws -> HookPlan {
    let time = now()
    plans = plans.filter { $0.value.plan.expiresAt > time }
    var files: [HookFileChange] = []
    var fingerprints: [String: String] = [:]
    for agent in ["claude", "codex"] where agentFound(agent) {
      let filePlan = try filePlan(agent: agent, install: action == .install)
      fingerprints[agent] = filePlan.fingerprint
      let change: HookFileChange.Change = !filePlan.changes ? .unchanged : filePlan.existed ? .modify : .create
      files.append(HookFileChange(
        agent: agent,
        path: displayPath(hooksPath(agent)),
        change: change,
        eventsAdded: filePlan.added,
        eventsRemoved: filePlan.removed,
        backupPath: change == .modify ? displayPath(hooksPath(agent)) + ".tamok-backup-" + Self.stamp(time) : nil
      ))
    }
    let plan = HookPlan(
      id: UUID().uuidString.lowercased(),
      action: action,
      files: files,
      expiresAt: time.addingTimeInterval(Self.planLifetime)
    )
    plans[plan.id] = StoredPlan(plan: plan, fingerprints: fingerprints)
    return plan
  }

  /// A plan that can still be applied, for the audit entry.
  func pendingPlan(planId: String) -> HookPlan? {
    plans[planId].map(\.plan)
  }

  /// Applies a plan from `plan(_:)` once. Refused when it expired, was used, or a file changed since.
  @discardableResult
  public func apply(planId: String) throws -> HookPlan {
    guard let stored = plans.removeValue(forKey: planId), stored.plan.expiresAt > now() else {
      throw WireError(code: .stalePrompt, message: "That plan expired. Review the changes again.")
    }
    let changed = stored.fingerprints.contains { HookFileEditor.fingerprint(hooksPath($0.key)) != $0.value }
    guard !changed else {
      throw WireError(code: .stalePrompt, message: "The hooks files changed on the Mac. Review the changes again.")
    }
    let time = now()
    for file in stored.plan.files where file.change != .unchanged {
      switch (file.agent, stored.plan.action) {
      case ("claude", .install): try claudeInstaller.install(now: time)
      case ("claude", .uninstall): try claudeInstaller.uninstall(now: time)
      case ("codex", .install): try codexInstaller.install(now: time)
      case ("codex", .uninstall): try codexInstaller.uninstall(now: time)
      default: break
      }
    }
    return stored.plan
  }

  var claudeInstaller: ClaudeHookInstaller {
    ClaudeHookInstaller(
      settingsPath: hooksPath("claude"),
      executablePath: environment.executablePath,
      socketPath: HookSocket.address(directory: directory).path
    )
  }

  var codexInstaller: CodexHookInstaller {
    CodexHookInstaller(
      hooksPath: hooksPath("codex"),
      executablePath: environment.executablePath,
      socketPath: HookSocket.address(directory: directory).path
    )
  }

  func filePlan(agent: String, install: Bool) throws -> HookFilePlan {
    agent == "claude" ? try claudeInstaller.plan(install: install) : try codexInstaller.plan(install: install)
  }

  func installedEvents(agent: String) throws -> [String] {
    agent == "claude" ? try claudeInstaller.installedEvents() : try codexInstaller.installedEvents()
  }

  func agentFound(_ agent: String) -> Bool {
    let folder = agent == "claude" ? ".claude" : ".codex"
    return FileManager.default.fileExists(atPath: environment.home.appending(path: folder).path)
  }

  func hooksPath(_ agent: String) -> String {
    environment.home.appending(path: agent == "claude" ? ".claude/settings.json" : ".codex/hooks.json").path
  }

  func displayPath(_ path: String) -> String {
    let home = environment.home.path
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
  }

  static func stamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: date)
  }
}
