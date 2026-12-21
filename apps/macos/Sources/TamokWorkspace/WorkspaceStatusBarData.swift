import Foundation
import TamokClient
import TamokProtocol

/// One active terminal or live session shown inside the status bar's Resource Manager popover.
struct WorkspaceTerminalResourceRow: Identifiable, Equatable {
  let id: String
  let key: HostSessionKey
  let title: String
  let folderName: String
  let folderPath: String?
  let agentMark: AgentIdentity.Mark?
  let backendLabel: String
  let usage: SessionResourceUsage?
  let isLocal: Bool
  let hostName: String?
}

/// Aggregate resource and terminal counts rendered by the Resources pill and popover.
struct WorkspaceResourceSummary: Equatable {
  let rows: [WorkspaceTerminalResourceRow]
  let terminalCount: Int
  let agentCount: Int
  let totalCPUPercent: Double?
  let totalMemoryBytes: UInt64?

  var pillTitle: String {
    let terminals = terminalCount == 1 ? "1 terminal" : "\(terminalCount) terminals"
    if agentCount == 0 {
      return terminals
    }
    let agents = agentCount == 1 ? "1 agent" : "\(agentCount) agents"
    return "\(terminals) · \(agents)"
  }

  func compactMetrics(locale: Locale = WorkspaceLocale.english) -> String? {
    var parts: [String] = []
    if let cpu = totalCPUPercent {
      parts.append(ResourceText.cpu(cpu))
    }
    if let memory = totalMemoryBytes, memory > 0 {
      parts.append(ResourceText.memory(memory, locale: locale))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

/// One detected listening TCP port across local terminals or live paired host sessions.
struct WorkspaceDetectedPort: Identifiable, Equatable {
  let id: String
  let port: ListeningPort
  let sessionKey: HostSessionKey
  let sessionTitle: String
  let hostName: String?
  let isLocal: Bool

  var displayHostPort: String {
    if isLocal {
      return "localhost:\(port.port)"
    }
    return "\(hostName ?? "remote"):\(port.port)"
  }

  var localURLString: String {
    ResourceText.localURL(port: port.port)?.absoluteString ?? "http://127.0.0.1:\(port.port)"
  }

  var copyableAddress: String {
    isLocal ? localURLString : displayHostPort
  }
}

/// Keeps the Mac awake when `tamok-host` is unavailable, using Foundation's idle-sleep activity assertion.
/// Display lock and screen sleep remain allowed.
final class LocalKeepAwakeAssertion {
  private var token: (any NSObjectProtocol)?

  var isActive: Bool {
    token != nil
  }

  func sync(shouldHold: Bool) {
    if shouldHold, token == nil {
      token = ProcessInfo.processInfo.beginActivity(
        options: .idleSystemSleepDisabled,
        reason: "Tamok Workspace Keep Awake"
      )
    } else if !shouldHold, let existing = token {
      ProcessInfo.processInfo.endActivity(existing)
      token = nil
    }
  }

  isolated deinit {
    if let existing = token {
      ProcessInfo.processInfo.endActivity(existing)
    }
  }
}

/// Factory wiring the status bar's Keep Awake pill into `HostKeepAwakeSettings`, live loopback hosts,
/// `tamok-host keep-awake`, or a local `UserDefaults` fallback when no host binary is installed.
enum WorkspaceKeepAwake {
  static let fallbackDefaultsKey = "workspace.statusBar.keepAwakeMode"

  static func makeSettings(
    for workspace: Workspace,
    bundledHost: BundledHostInstallation? = BundledHostInstallation.current
  ) -> HostKeepAwakeSettings {
    let dataDirectory = bundledHost?.dataDirectory ?? workspace.local?.hostConfigDirectory
    let helper = resolveHostHelper(workspace: workspace, bundledHost: bundledHost)
    return HostKeepAwakeSettings(
      readMode: { [weak workspace] in
        readCurrentMode(workspace: workspace, dataDirectory: dataDirectory)
      },
      writeMode: { [weak workspace] mode in
        await writeMode(mode, workspace: workspace, helper: helper, dataDirectory: dataDirectory)
      }
    )
  }

  private static func readCurrentMode(workspace: Workspace?, dataDirectory _: URL?) -> KeepAwakeMode {
    if let liveMode = workspace?.localHosts.compactMap(\.store.hostSettings?.keepAwakeMode).first {
      return liveMode
    }
    let defaults = workspace?.defaults ?? .standard
    return defaults.string(forKey: fallbackDefaultsKey).flatMap(KeepAwakeMode.init(rawValue:)) ?? .off
  }

  private static func writeMode(
    _ mode: KeepAwakeMode,
    workspace: Workspace?,
    helper _: URL?,
    dataDirectory _: URL?
  ) async -> Bool {
    if let connection = await MainActor.run(body: { workspace?.localHosts.first?.connection }) {
      do {
        try await connection.updateSettings([
          SettingChange(key: HostSettingKey.keepAwakeMode, value: .string(mode.rawValue)),
        ])
        await saveFallback(mode, workspace: workspace)
        return true
      } catch {
        return false
      }
    }
    await saveFallback(mode, workspace: workspace)
    return true
  }

  private static func saveFallback(_ mode: KeepAwakeMode, workspace: Workspace?) async {
    await MainActor.run {
      let defaults = workspace?.defaults ?? .standard
      defaults.set(mode.rawValue, forKey: fallbackDefaultsKey)
    }
  }

  static func resolveHostHelper(
    workspace: Workspace,
    bundledHost: BundledHostInstallation? = BundledHostInstallation.current
  ) -> URL? {
    if let bundled = bundledHost?.helper, FileManager.default.isExecutableFile(atPath: bundled.path) {
      return bundled
    }
    let home = workspace.local?.home ?? FileManager.default.homeDirectoryForCurrentUser
    let candidates = [
      home.appending(path: ".local/bin/tamok-host").path,
      "/opt/homebrew/bin/tamok-host",
      "/usr/local/bin/tamok-host",
    ]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
  }

  static func shouldHoldLocalAssertion(
    mode: KeepAwakeMode,
    activeAgentCount: Int,
    hasHostManagedKeepAwake: Bool
  ) -> Bool {
    guard !hasHostManagedKeepAwake else { return false }
    switch mode {
    case .off: return false
    case .whileWorking: return activeAgentCount > 0
    case .always: return true
    }
  }
}

extension Workspace {
  /// Snapshot of active local terminals, remote sessions, running agents, and aggregate sampled CPU/RAM.
  func statusBarResourceSummary() -> WorkspaceResourceSummary {
    let (localRows, matchedLoopbackIDs) = localResourceRows()
    let remoteRows = hostResourceRows(excludingLoopbackIDs: matchedLoopbackIDs)
    let rows = localRows + remoteRows
    let agentCount = rows.count { $0.agentMark != nil }
    let sampled = rows.compactMap(\.usage)
    let cpuValues = sampled.compactMap(\.cpuPercent)
    let totalCPU = cpuValues.isEmpty ? nil : cpuValues.reduce(0, +)
    let totalMemory = sampled.isEmpty ? nil : sampled.reduce(UInt64(0)) { $0 &+ $1.memoryBytes }

    return WorkspaceResourceSummary(
      rows: rows,
      terminalCount: rows.count,
      agentCount: agentCount,
      totalCPUPercent: totalCPU,
      totalMemoryBytes: totalMemory
    )
  }

  /// Deduplicated, port-sorted listening TCP dev-server ports across all active terminals and sessions.
  func statusBarDetectedPorts() -> [WorkspaceDetectedPort] {
    let summary = statusBarResourceSummary()
    var byKey: [String: WorkspaceDetectedPort] = [:]
    for row in summary.rows {
      guard let ports = row.usage?.listeningPorts, !ports.isEmpty else { continue }
      for port in ports {
        let dedupKey = "\(row.isLocal ? "local" : (row.hostName ?? row.key.hostId)):\(port.port)"
        if byKey[dedupKey] == nil {
          byKey[dedupKey] = WorkspaceDetectedPort(
            id: "\(row.id):\(port.id)",
            port: port,
            sessionKey: row.key,
            sessionTitle: row.title,
            hostName: row.hostName,
            isLocal: row.isLocal
          )
        }
      }
    }
    return byKey.values.sorted { lhs, rhs in
      lhs.port.port != rhs.port.port ? lhs.port.port < rhs.port.port : lhs.id < rhs.id
    }
  }

  private func localResourceRows() -> ([WorkspaceTerminalResourceRow], Set<String>) {
    guard let local else { return ([], []) }
    var rows: [WorkspaceTerminalResourceRow] = []
    var matchedHostSessionIDs: Set<String> = []
    for shell in local.sessions where !local.hasEnded(shell) && !local.agentUnavailable(shell) {
      let key = Self.key(for: shell.id)
      let folderPath = local.workingDirectory(for: shell)
      let folderName = URL(filePath: folderPath, directoryHint: .isDirectory).lastPathComponent
      let title = resolvedLocalTabTitle(for: shell)
      rows.append(WorkspaceTerminalResourceRow(
        id: "local:\(shell.id.uuidString)",
        key: key,
        title: title,
        folderName: folderName,
        folderPath: folderPath,
        agentMark: activeAgentMark(for: shell, in: local),
        backendLabel: shell.effectiveBackend.shortTitle,
        usage: resourceEntry(for: key)?.usage,
        isLocal: true,
        hostName: nil
      ))
      if let matchedID = matchedLocalHostSessionID(for: shell) {
        matchedHostSessionIDs.insert(matchedID)
      }
    }
    return (rows, matchedHostSessionIDs)
  }

  private func hostResourceRows(excludingLoopbackIDs: Set<String>) -> [WorkspaceTerminalResourceRow] {
    var rows: [WorkspaceTerminalResourceRow] = []
    for host in hosts where host.enabled && host.store.connection.isLive {
      let isLoopbackHost = host.endpoint.map(Self.isLoopback) == true
      for session in host.store.sessions.values.sorted(by: { $0.id < $1.id }) {
        if isLoopbackHost, excludingLoopbackIDs.contains(session.id) {
          continue
        }
        let mark = AgentIdentity(session: session).mark
        let isCodingAgent = [.claude, .codex, .opencode, .gemini, .pi, .kimi].contains(mark)
        let folderName = session.cwd.map { URL(filePath: $0, directoryHint: .isDirectory).lastPathComponent }
          ?? host.identity.name
        rows.append(WorkspaceTerminalResourceRow(
          id: "\(host.id):\(session.id)",
          key: HostSessionKey(hostId: host.id, sessionId: session.id),
          title: session.title,
          folderName: folderName,
          folderPath: session.cwd,
          agentMark: isCodingAgent ? mark : nil,
          backendLabel: host.identity.name,
          usage: host.store.resources.entry(for: session.id).usage,
          isLocal: isLoopbackHost,
          hostName: isLoopbackHost ? nil : host.identity.name
        ))
      }
    }
    return rows
  }

  private func activeAgentMark(for shell: LocalShell, in local: LocalWorkspace) -> AgentIdentity.Mark? {
    let detected = LocalLiveAgents.shared.mark(for: shell.id)
    let mark = detected ?? ((local.backend != nil || local.rosta != nil) ? shell.mark : nil)
    guard let mark, [.claude, .codex, .opencode, .gemini, .pi, .kimi].contains(mark) else { return nil }
    return mark
  }

  private func matchedLocalHostSessionID(for shell: LocalShell) -> String? {
    let prefix = shell.effectiveBackend == .rosta ? "keeper:" : "zmx:"
    let exact = prefix + shell.name
    for host in localHosts {
      if let id = host.store.sessions.keys.first(where: { $0 == exact || $0.hasPrefix(exact + "~") }) {
        return id
      }
    }
    return nil
  }
}
