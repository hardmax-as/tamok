import SwiftUI
import TamokClient
import TamokProtocol

// MARK: - CPU and memory per terminal (TAM-137)

extension Workspace {
  /// A tab's or row's figures. A paired session reads its own host's entry. A local terminal reads the entry that
  /// the host on this Mac keeps for its Rosta (`keeper:`) or zmx (`zmx:`) session, matched by name.
  func resourceEntry(for key: HostSessionKey) -> SessionResourceEntry? {
    guard let shell = localShell(key) else {
      return host(key.hostId)?.store.resources.entry(for: key.sessionId)
    }
    return localResourceEntry(for: shell)
  }

  func localResourceEntry(for shell: LocalShell) -> SessionResourceEntry? {
    let prefix = shell.effectiveBackend == .rosta ? "keeper:" : "zmx:"
    let exact = prefix + shell.name
    for host in localHosts {
      if let id = host.store.sessions.keys.first(where: { $0 == exact || $0.hasPrefix(exact + "~") }) {
        return host.store.resources.entry(for: id)
      }
    }
    return nil
  }

  /// Summed resident memory (bytes) and sampled session count across all live terminals/sessions in `paths`.
  /// Deduplicates by `(hostId, sessionId)` so a local Rosta/zmx tab is never counted twice.
  func memoryTotals(in paths: [String]) -> (bytes: UInt64, sessions: Int)? {
    let entries = resourceEntries(in: paths)
    var total: UInt64 = 0
    var sampled = 0
    for entry in entries {
      if let bytes = entry.usage?.memoryBytes, bytes > 0 {
        total &+= bytes
        sampled += 1
      }
    }
    return sampled > 0 ? (total, sampled) : nil
  }

  private func resourceEntries(in paths: [String]) -> [SessionResourceEntry] {
    let normalized = Set(paths.map(LocalWorkspace.normalizedSidebarPath))
    guard !normalized.isEmpty else { return [] }

    var entries: [SessionResourceEntry] = []
    var seenKeys: Set<String> = []
    func appendUnique(hostId: String, sessionId: String, entry: SessionResourceEntry) {
      if seenKeys.insert(hostId + "\u{0}" + sessionId).inserted {
        entries.append(entry)
      }
    }

    appendLocalShellResourceEntries(in: normalized, append: appendUnique)
    for host in localHosts {
      for session in host.store.sessions.values {
        guard let cwd = session.cwd,
              normalized.contains(LocalWorkspace.normalizedSidebarPath(cwd))
        else { continue }
        appendUnique(hostId: host.id, sessionId: session.id, entry: host.store.resources.entry(for: session.id))
      }
    }
    return entries
  }

  private func appendLocalShellResourceEntries(
    in normalizedPaths: Set<String>,
    append: (String, String, SessionResourceEntry) -> Void
  ) {
    guard let local else { return }
    for shell in local.sessions where !local.hasEnded(shell) {
      let folderMatch = normalizedPaths.contains(LocalWorkspace.normalizedSidebarPath(shell.folder))
      let cwdMatch = normalizedPaths.contains(LocalWorkspace.normalizedSidebarPath(local.workingDirectory(for: shell)))
      guard folderMatch || cwdMatch else { continue }
      let exact = (shell.effectiveBackend == .rosta ? "keeper:" : "zmx:") + shell.name
      for host in localHosts {
        if let id = host.store.sessions.keys.first(where: { $0 == exact || $0.hasPrefix(exact + "~") }) {
          append(host.id, id, host.store.resources.entry(for: id))
          break
        }
      }
    }
  }

  /// The tooltip line, read when the tab's own tooltip watch asks.
  func resourceSummary(for key: HostSessionKey?) -> String? {
    key.flatMap { resourceEntry(for: $0)?.usage }.map { ResourceText.summary($0) }
  }
}

extension ResourceText {
  /// Below this the tab shows nothing, so idle and lightly used terminals keep a plain tab.
  static let tabMinimum = 10.0

  /// High-memory visual emphasis threshold (4 GiB) for optional sidebar/tab memory badges.
  static let highMemoryWarningBytes: UInt64 = 4 * 1_073_741_824

  /// "CPU 12% · Memory 840 MB · 14 processes", for tooltips and VoiceOver.
  static func summary(_ usage: SessionResourceUsage, locale: Locale = .autoupdatingCurrent) -> String {
    let processes = usage.processes == 1 ? "1 process" : "\(usage.processes) processes"
    let cpu = usage.cpuPercent.map(cpu) ?? unknownCPU
    return "CPU \(cpu) · Memory \(memory(usage.memoryBytes, locale: locale)) · \(processes)"
  }

  /// "12% · 840 MB", for a sidebar row.
  static func detail(_ usage: SessionResourceUsage, locale: Locale = .autoupdatingCurrent) -> String {
    "\(usage.cpuPercent.map(cpu) ?? unknownCPU) · \(memory(usage.memoryBytes, locale: locale))"
  }

  /// Compact inline label for a terminal tab: CPU (when >= 10%) and optional opt-in memory.
  static func tabMetrics(
    _ usage: SessionResourceUsage,
    showMemory: Bool,
    locale: Locale = WorkspaceLocale.english
  ) -> String? {
    let cpuPart: String? = if let cpu = usage.cpuPercent, cpu >= tabMinimum {
      self.cpu(cpu)
    } else {
      nil
    }
    let memoryPart: String? = showMemory && usage.memoryBytes > 0
      ? memory(usage.memoryBytes, locale: locale)
      : nil
    switch (cpuPart, memoryPart) {
    case let (cpu?, mem?): return "\(cpu) · \(mem)"
    case let (cpu?, nil): return cpu
    case let (nil, mem?): return mem
    case (nil, nil): return nil
    }
  }
}

/// Optional summed RAM badge for a repository, worktree, or folder row in the sidebar.
/// Isolates observation to this leaf view so resource samples never redraw the surrounding sidebar list.
struct SidebarMemoryBadge: View {
  let workspace: Workspace
  let paths: [String]
  var settings: WorkspaceStatusBarSettings?

  private var resolvedSettings: WorkspaceStatusBarSettings {
    settings ?? WorkspaceStatusBarSettings.shared(for: workspace.defaults ?? .standard)
  }

  var body: some View {
    if resolvedSettings.showSidebarMemory, let totals = workspace.memoryTotals(in: paths) {
      let label = ResourceText.memory(totals.bytes, locale: WorkspaceLocale.english)
      let noun = totals.sessions == 1 ? "session" : "sessions"
      let isHigh = totals.bytes >= ResourceText.highMemoryWarningBytes
      Text(verbatim: label)
        .font(.caption2.monospacedDigit())
        .foregroundStyle(isHigh ? TabStatusMark.warmAmber : .secondary)
        .lineLimit(1)
        .fixedSize()
        .help("Memory \(label) across \(totals.sessions) active \(noun)")
        .accessibilityLabel(Text(verbatim: "Memory \(label)"))
        .accessibilityIdentifier("sidebar.memory")
    }
  }
}

/// A tab's CPU figure while its terminal is busy, optional opt-in memory badge, and compact listening-port chips
/// (`TAM-137`, `TAM-245`). Only this view reads the entry, so a new sample redraws it and not the tab bar.
struct TabCPU: View {
  let workspace: Workspace
  let key: HostSessionKey?
  var settings: WorkspaceStatusBarSettings?

  private var resolvedSettings: WorkspaceStatusBarSettings {
    settings ?? WorkspaceStatusBarSettings.shared(for: workspace.defaults ?? .standard)
  }

  var body: some View {
    if let key, let usage = workspace.resourceEntry(for: key)?.usage {
      let showMemory = resolvedSettings.showTabMemory
      let metrics = ResourceText.tabMetrics(usage, showMemory: showMemory)
      let ports = usage.listeningPorts ?? []
      let highMemory = showMemory && usage.memoryBytes >= ResourceText.highMemoryWarningBytes
      if let metrics, ports.isEmpty {
        Text(verbatim: metrics)
          .font(.caption2.monospacedDigit())
          .foregroundStyle(highMemory ? TabStatusMark.warmAmber : .secondary)
          .fixedSize()
          .accessibilityLabel(Text(verbatim: ResourceText.summary(usage, locale: WorkspaceLocale.english)))
          .accessibilityIdentifier("reader.tabCPU")
      } else if !ports.isEmpty {
        HStack(spacing: 4) {
          if let metrics {
            Text(verbatim: metrics)
              .font(.caption2.monospacedDigit())
              .foregroundStyle(highMemory ? TabStatusMark.warmAmber : .secondary)
              .fixedSize()
              .accessibilityLabel(Text(verbatim: ResourceText.summary(usage, locale: WorkspaceLocale.english)))
              .accessibilityIdentifier("reader.tabCPU")
          }
          ListeningPortChips(workspace: workspace, key: key, ports: ports, compact: true)
        }
      }
    }
  }
}

/// A sidebar row's CPU and memory, with the full summary as its tooltip.
struct ResourceDetail: View {
  let workspace: Workspace
  let key: HostSessionKey

  var body: some View {
    if let usage = workspace.resourceEntry(for: key)?.usage {
      Text(verbatim: ResourceText.detail(usage))
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .help(ResourceText.summary(usage))
        .accessibilityLabel(Text(verbatim: ResourceText.summary(usage)))
        .accessibilityIdentifier("sidebar.resources")
    }
  }
}

/// One paired session in the sidebar: title, then host, state and, while sampled, CPU and memory. Its own view, so a
/// new sample redraws this row and not the list.
struct SessionSidebarRow: View {
  let workspace: Workspace
  let key: HostSessionKey
  let title: String
  let hostName: String
  let state: SessionState
  let parkingLabel: String?

  var body: some View {
    let usage = workspace.resourceEntry(for: key)?.usage
    let ports = usage?.listeningPorts ?? []
    let stateLabel = TabStatusMark.label(for: state)
    let caption = [hostName, parkingLabel ?? stateLabel, usage.map { ResourceText.detail($0) }].compactMap(\.self)
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        TabStatusMark(state: state)
        Text(verbatim: title).lineLimit(1)
      }
      Text(verbatim: caption.joined(separator: " · "))
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
      if !ports.isEmpty {
        ListeningPortChips(workspace: workspace, key: key, ports: ports, compact: false)
      }
    }
    .help(usage.map { ResourceText.summary($0) } ?? "")
    .accessibilityElement(children: ports.isEmpty ? .ignore : .contain)
    .accessibilityLabel(
      Text(verbatim: [title, hostName, stateLabel, parkingLabel, usage.map { ResourceText.summary($0) }]
        .compactMap(\.self)
        .joined(separator: ", "))
    )
  }
}
