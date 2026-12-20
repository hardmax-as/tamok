import SwiftUI
import TamokClient
import TamokProtocol

/// Optional, skippable final onboarding step for Njunis (TAM-152).
struct NjunisOnboardingStep: View {
  let settings: HostSettingsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      StepTitle(
        title: "Do you bill agent time to clients?",
        message: "Njunis is a separate local-first Mac app by Hardmax AS that turns coding-agent sessions into "
          + "billable hours on your Today card. Tamok never requires it."
      )
      NjunisIntegrationCard(model: settings, showToggle: false)
      RestartNotice(model: settings)
      ErrorLine(model: settings)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("onboarding-njunis")
    .task(id: settings.store.connection.isLive) {
      if settings.store.connection.isLive {
        if settings.settings == nil {
          await settings.load()
        }
        await settings.loadNjunisStatus()
      }
    }
    .task(id: settings.njunisProgress?.phase) {
      guard settings.njunisProgress?.phase == .awaitingSetup else { return }
      while !Task.isCancelled, settings.njunisProgress?.phase == .awaitingSetup {
        try? await Task.sleep(for: .seconds(2))
        await settings.loadNjunisStatus()
      }
    }
  }
}

/// Shared Njunis status, verified one-tap install, and earnings toggle card for Onboarding and Settings (TAM-152).
struct NjunisIntegrationCard: View {
  let model: HostSettingsModel
  var showToggle = true

  private var progress: NjunisInstallProgress? {
    model.njunisProgress
  }

  private var njunisTool: DetectedTool? {
    model.settings?.tools.first { $0.id == "njunis" }
  }

  private var isConnected: Bool {
    progress?.phase == .connected || njunisTool?.state == .connected
  }

  private var isWorking: Bool {
    model.isInstallingNjunis || progress?.isInProgress == true
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .center, spacing: 12) {
        statusBadge
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text("Njunis")
              .font(.hanken(.body, weight: .semibold))
              .foregroundStyle(Palette.ink)
            if let version = progress?.version {
              Text(verbatim: "v\(version)")
                .font(.hanken(.caption))
                .foregroundStyle(Palette.inkSecondary)
                .monospacedDigit()
            }
          }
          Text(verbatim: statusText)
            .font(.hanken(.footnote))
            .foregroundStyle(statusColor)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("njunis-install-status")
        }
        Spacer(minLength: 8)
        if isWorking {
          ProgressView().controlSize(.small)
        } else if showToggle, canToggle {
          Toggle("Njunis earnings", isOn: Binding(
            get: { model.settings?.njunisEnabled ?? false },
            set: { on in Task { await model.set(HostSettingKey.njunisEnabled, on) } }
          ))
          .labelsHidden()
          .disabled(model.saving.contains(HostSettingKey.njunisEnabled))
          .accessibilityIdentifier("setting-\(HostSettingKey.njunisEnabled)")
        }
      }

      if model.canInstallNjunis {
        actionRow
      }

      Text(
        "Installed on your Mac from releases.njunis.app after verifying SHA-256, Apple Developer ID "
          + "(QS22KUQ4QT), and notarization. You confirm capture setup inside Njunis on the Mac."
      )
      .font(.hanken(.caption))
      .foregroundStyle(Palette.inkSecondary)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(16)
    .cardBackground()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("njunis-integration-card")
  }

  private var canToggle: Bool {
    if isConnected {
      return true
    }
    guard let state = njunisTool?.state else { return false }
    return [.off, .connected, .available].contains(state)
  }

  private var statusBadge: some View {
    Image(systemName: isConnected ? "checkmark.circle.fill" : "clock.badge.checkmark")
      .font(.system(size: 18, weight: .semibold))
      .foregroundStyle(isConnected ? Palette.working : Palette.onInk)
      .frame(width: 38, height: 38)
      .background(isConnected ? Palette.working.opacity(0.14) : Palette.ink, in: .circle)
      .accessibilityHidden(true)
  }

  private var statusColor: Color {
    switch progress?.phase {
    case .connected: Palette.working
    case .failed: Palette.failed
    default: isConnected ? Palette.working : Palette.inkSecondary
    }
  }

  private var statusText: String {
    if let message = progress?.message, !message.isEmpty {
      return message
    }
    if isConnected {
      return "Connected on your Mac."
    }
    if let hint = njunisTool?.hint {
      return hint
    }
    return "See what your agents earn on your Today card."
  }

  @ViewBuilder
  private var actionRow: some View {
    switch progress?.phase {
    case .connected:
      EmptyView()
    case .awaitingSetup:
      HStack(spacing: 10) {
        Button("Reopen setup on Mac") {
          Task { await model.installNjunis() }
        }
        .buttonStyle(.chip)
        .disabled(isWorking)
        .accessibilityIdentifier("njunis-reopen-setup")

        Button("Check status") {
          Task { await model.loadNjunisStatus() }
        }
        .buttonStyle(.chip)
        .disabled(model.isLoadingNjunis)
        .accessibilityIdentifier("njunis-check-status")
      }
    case .checking, .downloading, .verifying, .installing:
      EmptyView()
    case .unsupported:
      EmptyView()
    default:
      if !isConnected {
        Button(progress?.appInstalled == true ? "Set up Njunis on Mac" : "Install & connect on Mac") {
          Task { await model.installNjunis() }
        }
        .buttonStyle(.chip)
        .disabled(isWorking || !model.canInstallNjunis)
        .accessibilityIdentifier("njunis-install-button")
      }
    }
  }
}
