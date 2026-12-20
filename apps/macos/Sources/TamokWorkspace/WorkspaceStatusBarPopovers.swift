import SwiftUI
import TamokClient
import TamokProtocol

// MARK: - Usage Limits Popover

struct UsageLimitsPopover: View {
  let usage: WorkspaceUsage
  let now: Date
  let lastUpdatedAt: Date?
  let refreshing: Bool
  var accountStore: AgentAccountStore = .shared
  var installedMark: (AgentIdentity.Mark) -> CGImage? = { _ in nil }
  let onRefresh: () -> Void
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if usage.providerSections.isEmpty {
            emptyState
          } else {
            ForEach(usage.providerSections) { section in
              providerCard(section)
            }
          }
          AgentAccountSwitcherSection(
            accountStore: accountStore,
            now: now,
            onRefreshNeeded: onRefresh
          )
        }
      }
      .frame(maxHeight: 420)
      .fixedSize(horizontal: false, vertical: true)
      if let lastUpdatedAt {
        Text("Updated \(WorkspaceLocale.shortenedTime(lastUpdatedAt))")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .padding(14)
    .frame(width: 360)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("statusBar.usage.popover")
  }

  private var header: some View {
    HStack {
      Text("Usage Limits").font(.headline)
      Spacer()
      Button(action: onRefresh) {
        HStack(spacing: 4) {
          if refreshing {
            ProgressView().controlSize(.mini)
          } else {
            Image(systemName: "arrow.clockwise")
          }
          Text("Refresh")
        }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(refreshing)
      .accessibilityIdentifier("statusBar.usage.refresh")
    }
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("No usage limits reported yet.")
        .font(.callout.weight(.medium))
      Text("Local Claude Code, Codex, and Gemini quotas appear here once available, along with paired hosts.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(.vertical, 6)
  }

  private func providerCard(_ section: WorkspaceUsage.ProviderSection) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        providerIcon(section.provider)
        Text(verbatim: section.provider.name).font(.subheadline.weight(.semibold))
      }
      ForEach(section.windows) { reading in
        windowRow(reading)
      }
    }
    .padding(10)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
  }

  private func windowRow(_ reading: WorkspaceUsage.Reading) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(verbatim: reading.shortPeriodLabel).font(.caption.weight(.medium))
        Spacer()
        Text(verbatim: reading.value(locale: locale))
          .font(.caption.monospacedDigit().weight(.semibold))
          .foregroundStyle(Self.tintColor(for: reading.statusBarLevel))
      }
      if let fraction = reading.progressFraction {
        ProgressView(value: fraction, total: 1)
          .tint(Self.progressColor(for: reading.statusBarLevel))
          .controlSize(.small)
      }
      Text(verbatim: reading.popoverSubtitle(from: now))
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private func providerIcon(_ provider: AgentIdentity) -> some View {
    let installed = installedMark(provider.mark)
    if let image = installed ?? SidebarAgentMark.image(provider.mark, scheme: scheme) {
      Image(decorative: image, scale: 1)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: 15, height: 15)
        .clipShape(RoundedRectangle(cornerRadius: installed != nil ? 3.5 : 0, style: .continuous))
    } else {
      Image(systemName: "sparkles")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  static func tintColor(for level: WorkspaceUsage.Level) -> Color {
    switch level {
    case .normal: .primary
    case .warning: .orange
    case .critical: .red
    }
  }

  static func progressColor(for level: WorkspaceUsage.Level) -> Color {
    switch level {
    case .normal: .accentColor
    case .warning: .orange
    case .critical: .red
    }
  }
}

// MARK: - Keep Awake Popover

struct KeepAwakePopover: View {
  let settings: HostKeepAwakeSettings
  var externalBlockers: [ExternalKeepAwakeBlocker] = []
  let onSelect: (KeepAwakeMode) -> Void

  var body: some View {
    let active = settings.mode != .off || !externalBlockers.isEmpty
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: active ? "cup.and.saucer.fill" : "cup.and.saucer")
          .foregroundStyle(
            settings.mode != .off ? Color
              .orange : (externalBlockers.isEmpty ? Color.secondary : TabStatusMark.warmAmber)
          )
        Text("Keep Mac Awake").font(.headline)
        Spacer()
        if settings.saving {
          ProgressView().controlSize(.mini)
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        ForEach(KeepAwakeMode.allCases, id: \.self) { mode in
          modeRow(mode)
        }
      }
      .disabled(settings.saving)
      if let error = settings.errorMessage {
        Text(verbatim: error)
          .font(.caption)
          .foregroundStyle(.red)
      }
      if !externalBlockers.isEmpty {
        Divider()
        externalBlockersSection
      }
      Text("Your display can still lock and sleep while your Mac and coding agents stay awake.")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(width: 320)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("statusBar.keepAwake.popover")
  }

  private var externalBlockersSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: "bolt.shield")
          .font(.caption)
          .foregroundStyle(TabStatusMark.warmAmber)
        Text("External Keep Awake Active")
          .font(.caption.weight(.semibold))
      }
      VStack(alignment: .leading, spacing: 4) {
        ForEach(externalBlockers) { blocker in
          HStack(spacing: 6) {
            Text(verbatim: blocker.processName)
              .font(.caption.weight(.medium))
              .lineLimit(1)
            Text(verbatim: "PID \(blocker.pid)")
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(verbatim: blocker.assertionDescription)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
        }
      }
      Text("Managed outside Tamok — Tamok never stops external processes.")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("statusBar.keepAwake.external")
  }

  private func modeRow(_ mode: KeepAwakeMode) -> some View {
    let selected = settings.mode == mode
    let activeHighlight = selected && mode != .off
    return Button {
      onSelect(mode)
    } label: {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(activeHighlight ? Color.orange : Color.secondary)
          .padding(.top, 1)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: mode.title).font(.callout.weight(.medium))
          Text(verbatim: mode.detail).font(.caption).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }
      .padding(8)
      .background(
        activeHighlight
          ? Color.orange.opacity(0.14)
          : (selected ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04)),
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("statusBar.keepAwake.option.\(mode.rawValue)")
  }
}

// MARK: - Resource Manager Popover

struct ResourceManagerPopover: View {
  let summary: WorkspaceResourceSummary
  var settings: WorkspaceStatusBarSettings?
  var installedMark: (AgentIdentity.Mark) -> CGImage? = { _ in nil }
  let onSelectTerminal: (HostSessionKey) -> Void
  let onOpenWorktreeCleanup: () -> Void
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      if summary.rows.isEmpty {
        Text("No active terminals or agent sessions.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .padding(.vertical, 6)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(summary.rows) { row in
              terminalRow(row)
            }
          }
        }
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: true)
      }
      if let settings {
        Divider()
        HStack(spacing: 12) {
          Toggle("Sidebar RAM", isOn: Bindable(settings).showSidebarMemory)
            .accessibilityIdentifier("statusBar.resources.showSidebarMemory")
          Toggle("Tab RAM", isOn: Bindable(settings).showTabMemory)
            .accessibilityIdentifier("statusBar.resources.showTabMemory")
        }
        .toggleStyle(.checkbox)
        .font(.caption)
      }
      Divider()
      Button(action: onOpenWorktreeCleanup) {
        HStack {
          Image(systemName: "externaldrive.badge.timemachine")
          Text("Worktree Storage & Cleanup…")
          Spacer()
          Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.regular)
      .accessibilityIdentifier("statusBar.resources.worktreeCleanup")
    }
    .padding(14)
    .frame(width: 360)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("statusBar.resources.popover")
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text("Resources").font(.headline)
        Spacer()
        if let metrics = summary.compactMetrics(locale: locale) {
          Text(verbatim: metrics)
            .font(.caption.monospacedDigit().weight(.medium))
            .foregroundStyle(.secondary)
        }
      }
      Text(verbatim: summary.pillTitle)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private func terminalRow(_ row: WorkspaceTerminalResourceRow) -> some View {
    Button {
      onSelectTerminal(row.key)
    } label: {
      HStack(spacing: 8) {
        rowIcon(row.agentMark)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: row.title)
            .font(.callout.weight(.medium))
            .lineLimit(1)
          HStack(spacing: 6) {
            Text(verbatim: row.folderName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(verbatim: "· \(row.backendLabel)").font(.caption2).foregroundStyle(.tertiary)
          }
        }
        Spacer(minLength: 6)
        if let usage = row.usage {
          Text(verbatim: ResourceText.detail(usage, locale: locale))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      .padding(8)
      .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(row.folderPath ?? row.title)
    .accessibilityIdentifier("statusBar.resources.row.\(row.id)")
  }

  @ViewBuilder
  private func rowIcon(_ mark: AgentIdentity.Mark?) -> some View {
    let installed = mark.flatMap(installedMark)
    if let mark, let image = installed ?? SidebarAgentMark.image(mark, scheme: scheme) {
      Image(decorative: image, scale: 1)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: 15, height: 15)
        .clipShape(RoundedRectangle(cornerRadius: installed != nil ? 3.5 : 0, style: .continuous))
    } else {
      Image(systemName: "terminal")
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(width: 15, height: 15)
    }
  }
}
