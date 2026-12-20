import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

extension WorkspaceStatusBar {
  func usagePill(_ currentUsage: WorkspaceUsage) -> some View {
    let shown = currentUsage.statusBarProviders
    let worstLevel = worstStatusLevel(in: shown)
    let refreshing = refreshingUsage || localUsage.refreshing
    // Only the local store probes; without it nothing is pending.
    let probing = localUsage.firstProbePending && workspace.local != nil
    return Button {
      referenceDate = Date()
      showsUsage.toggle()
    } label: {
      HStack(spacing: 6) {
        if shown.isEmpty {
          Image(systemName: "gauge.medium")
            .foregroundStyle(.secondary)
          Text("Usage")
            .foregroundStyle(.secondary)
        } else {
          ViewThatFits(in: .horizontal) {
            providerCapsules(shown, refreshing: refreshing, probing: probing).fixedSize()
            ScrollView(.horizontal) { providerCapsules(shown, refreshing: refreshing, probing: probing) }
              .scrollIndicators(.hidden)
          }
        }
      }
      .padding(.horizontal, shown.isEmpty ? 8 : 4)
      .padding(.vertical, 2)
      .background {
        if shown.isEmpty {
          pillSurface(tint: nil, hovered: hoveredPill == "usage")
        }
      }
      .contentShape(Capsule())
    }
    .onHover { setHovered("usage", $0) }
    .help("Usage limits across local and paired agents")
    .accessibilityLabel("Usage limits")
    .accessibilityValue(
      shown.isEmpty
        ? "No usage data yet"
        : shown.map { "\($0.provider.name) \($0.statusValue(locale: locale, firstProbePending: probing))" }
        .joined(separator: ", ") + (refreshing ? ", refreshing" : "")
    )
    .accessibilityIdentifier("statusBar.usage")
    .popover(isPresented: $showsUsage, arrowEdge: .bottom) {
      usagePopover(currentUsage)
    }
    .foregroundStyle(worstLevel == .normal ? Color.primary : UsageLimitsPopover.tintColor(for: worstLevel))
  }

  private func usagePopover(_ currentUsage: WorkspaceUsage) -> some View {
    UsageLimitsPopover(
      usage: currentUsage,
      now: referenceDate,
      lastUpdatedAt: localUsage.lastUpdatedAt,
      refreshing: refreshingUsage || localUsage.refreshing,
      installedMark: workspace.installedMark,
      onRefresh: requestUsageRefresh
    )
    .preferredColorScheme(popoverColorScheme)
    .environment(\.locale, WorkspaceLocale.english)
  }

  private func providerCapsules(
    _ providers: [WorkspaceUsage.Reading], refreshing: Bool, probing: Bool
  ) -> some View {
    let isFlat = settings.barStyle == .hairlineFlat
    return HStack(spacing: isFlat ? 2 : 5) {
      ForEach(Array(providers.enumerated()), id: \.element.id) { index, reading in
        if isFlat, index > 0 {
          hairlineDivider
        }
        let tint = isFlat ? nil : capsuleTint(for: reading.statusBarLevel)
        HStack(spacing: 4) {
          let installed = workspace.installedMark(reading.provider.mark)
          if let image = installed ?? SidebarAgentMark.image(reading.provider.mark, scheme: scheme) {
            let side: CGFloat = typeSize.isAccessibilitySize ? 16 : 13
            Image(decorative: image, scale: 1)
              .resizable()
              .interpolation(.high)
              .scaledToFit()
              .frame(width: side, height: side)
              .clipShape(RoundedRectangle(cornerRadius: installed != nil ? side * 0.22 : 0, style: .continuous))
          } else {
            Image(systemName: "sparkles").font(.caption2)
          }
          Text(verbatim: reading.provider.name)
            .foregroundStyle(isFlat ? .secondary : .primary)
          Text(verbatim: reading.statusValue(locale: locale, firstProbePending: probing))
            .monospacedDigit()
            .fontWeight(reading.statusBarLevel == .normal ? (isFlat ? .medium : .regular) : .semibold)
            .foregroundStyle(
              reading.observation.percent == nil
                ? Color.secondary
                : UsageLimitsPopover.tintColor(for: reading.statusBarLevel)
            )
        }
        .lineLimit(1)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background { pillSurface(tint: tint, hovered: hoveredPill == "usage" || hoveredPill == reading.id) }
        .onHover { setHovered(reading.id, $0) }
        .help(
          "\(reading.title) · \(reading.popoverSubtitle(from: referenceDate))" + (refreshing ? " · Refreshing…" : "")
        )
      }
    }
  }

  func portsPill(_ ports: [WorkspaceDetectedPort]) -> some View {
    let label = ports.count == 1 ? "1 port" : "\(ports.count) ports"
    let isFlat = settings.barStyle == .hairlineFlat
    return Button {
      showsPorts.toggle()
    } label: {
      HStack(spacing: 4) {
        Circle().fill(isFlat ? TabStatusMark.aurora : .green).frame(width: 6, height: 6).accessibilityHidden(true)
        Text(verbatim: label).monospacedDigit()
          .foregroundStyle(isFlat ? .secondary : .primary)
      }
      .lineLimit(1)
      .padding(.horizontal, isFlat ? 7 : 8)
      .padding(.vertical, 2)
      .background { pillSurface(tint: isFlat ? nil : .green, hovered: hoveredPill == "ports") }
      .contentShape(itemShape)
    }
    .onHover { setHovered("ports", $0) }
    .help("Detected listening dev-server ports")
    .accessibilityLabel("Listening ports")
    .accessibilityValue(label)
    .accessibilityIdentifier("statusBar.ports")
    .popover(isPresented: $showsPorts, arrowEdge: .bottom) {
      ListeningPortsPopover(ports: ports)
        .preferredColorScheme(popoverColorScheme)
        .environment(\.locale, WorkspaceLocale.english)
    }
  }

  func resourcesPill(_ summary: WorkspaceResourceSummary) -> some View {
    let metrics = summary.compactMetrics(locale: locale)
    return Button {
      showsResources.toggle()
    } label: {
      HStack(spacing: 5) {
        Image(systemName: "cpu")
          .foregroundStyle(.secondary)
        Text(verbatim: summary.pillTitle)
          .monospacedDigit()
        if let metrics {
          Text(verbatim: "· \(metrics)")
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, settings.barStyle == .hairlineFlat ? 7 : 8)
      .padding(.vertical, 2)
      .background { pillSurface(tint: nil, hovered: hoveredPill == "resources") }
      .contentShape(itemShape)
    }
    .onHover { setHovered("resources", $0) }
    .help("Active terminals, running agents, and worktree storage cleanup")
    .accessibilityLabel("Resources and worktree cleanup")
    .accessibilityValue(metrics.map { "\(summary.pillTitle), \($0)" } ?? summary.pillTitle)
    .accessibilityIdentifier("statusBar.resources")
    .popover(isPresented: $showsResources, arrowEdge: .bottom) {
      ResourceManagerPopover(
        summary: summary,
        settings: settings,
        installedMark: workspace.installedMark,
        onSelectTerminal: { key in
          showsResources = false
          workspace.select(key)
        },
        onOpenWorktreeCleanup: {
          showsResources = false
          WorktreeCleanupPresenter.present(for: workspace)
        }
      )
      .preferredColorScheme(popoverColorScheme)
      .environment(\.locale, WorkspaceLocale.english)
    }
  }

  var keepAwakePill: some View {
    let presentation = KeepAwakePillPresentation(
      mode: keepAwake.mode,
      externalBlockers: externalKeepAwakeBlockers
    )
    return Button {
      keepAwake.reload()
      Task { await refreshExternalKeepAwake() }
      showsKeepAwake.toggle()
    } label: {
      HStack(spacing: 4) {
        Image(systemName: presentation.iconName)
          .foregroundStyle(presentation.iconColor)
        Text(verbatim: presentation.label)
          .foregroundStyle(presentation.labelColor)
          .fontWeight(presentation.isActive ? .medium : .regular)
      }
      .lineLimit(1)
      .padding(.horizontal, settings.barStyle == .hairlineFlat ? 7 : 8)
      .padding(.vertical, 2)
      .background {
        pillSurface(
          tint: settings.barStyle == .hairlineFlat ? nil : presentation.pillTint,
          hovered: hoveredPill == "keepAwake"
        )
      }
      .contentShape(itemShape)
    }
    .onHover { setHovered("keepAwake", $0) }
    .help(presentation.tooltip)
    .accessibilityLabel("Keep Mac Awake")
    .accessibilityValue(presentation.accessibilityValue)
    .accessibilityIdentifier("statusBar.keepAwake")
    .popover(isPresented: $showsKeepAwake, arrowEdge: .bottom) {
      KeepAwakePopover(settings: keepAwake, externalBlockers: externalKeepAwakeBlockers) { nextMode in
        Task {
          await keepAwake.select(nextMode)
          syncLocalKeepAwakeAssertion(agentCount: resources.agentCount)
        }
      }
      .preferredColorScheme(popoverColorScheme)
      .environment(\.locale, WorkspaceLocale.english)
    }
  }

  var cliToolsPill: some View {
    Button {
      showsCLI.toggle()
      if showsCLI, cliStore.statuses.isEmpty {
        Task { await cliStore.inspect() }
      }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: "wrench.and.screwdriver")
          .foregroundStyle(.secondary)
        Text(verbatim: cliStore.statuses.isEmpty ? "CLIs" : "CLIs (\(cliStore.installedCount))")
          .monospacedDigit()
      }
      .lineLimit(1)
      .padding(.horizontal, settings.barStyle == .hairlineFlat ? 7 : 8)
      .padding(.vertical, 2)
      .background { pillSurface(tint: nil, hovered: hoveredPill == "cliTools") }
      .contentShape(itemShape)
    }
    .onHover { setHovered("cliTools", $0) }
    .help("Inspect local CLI versions and update commands")
    .accessibilityLabel("CLI tools and updates")
    .accessibilityIdentifier("statusBar.cliTools")
    .popover(isPresented: $showsCLI, arrowEdge: .bottom) {
      CLIToolsPopover(
        store: cliStore,
        canRunInTerminal: workspace.local?.canStart == true,
        onRefresh: { Task { await cliStore.inspect() } },
        onCopyCommand: { command in
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(command, forType: .string)
        },
        onRunInTerminal: runCLIUpdateInTerminal,
        onRunBatchInTerminal: runCLICommandInTerminal
      )
      .preferredColorScheme(popoverColorScheme)
      .environment(\.locale, WorkspaceLocale.english)
    }
  }

  private var popoverColorScheme: ColorScheme {
    backdrop == .light ? .light : .dark
  }

  private func setHovered(_ id: String, _ hovering: Bool) {
    if hovering {
      hoveredPill = id
    } else if hoveredPill == id {
      hoveredPill = nil
    }
  }

  private var itemShape: AnyShape {
    settings.barStyle == .hairlineFlat
      ? AnyShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
      : AnyShape(Capsule())
  }

  @ViewBuilder
  private func pillSurface(tint: Color?, hovered: Bool = false) -> some View {
    if settings.barStyle == .hairlineFlat {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .fill(Color.primary.opacity(hovered ? (backdrop == .light ? 0.07 : 0.08) : 0))
        .animation(.easeOut(duration: 0.12), value: hovered)
    } else {
      let baseFill: Double = solid ? (tint == nil ? 0.10 : 0.22) : (tint == nil ? 0.07 : 0.14)
      let baseStroke: Double = solid ? (tint == nil ? 0.26 : 0.55) : (tint == nil ? 0.13 : 0.34)
      let fillOpacity = hovered ? min(1, baseFill + (tint == nil ? 0.09 : 0.10)) : baseFill
      let strokeOpacity = hovered ? min(1, baseStroke + (tint == nil ? 0.14 : 0.16)) : baseStroke
      let base = tint ?? Color.primary
      Capsule()
        .fill(base.opacity(fillOpacity))
        .overlay {
          Capsule().strokeBorder(base.opacity(strokeOpacity), lineWidth: hovered ? 1 : 0.75)
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
  }

  private func capsuleTint(for level: WorkspaceUsage.Level) -> Color? {
    switch level {
    case .normal: nil
    case .warning: .orange
    case .critical: .red
    }
  }

  private func worstStatusLevel(in providers: [WorkspaceUsage.Reading]) -> WorkspaceUsage.Level {
    if providers.contains(where: { $0.statusBarLevel == .critical }) {
      return .critical
    }
    if providers.contains(where: { $0.statusBarLevel == .warning }) {
      return .warning
    }
    return .normal
  }
}
