import SwiftUI
import TamokProtocol

/// Shared status and verified install controls for Njunis in Workspace Onboarding and Settings (TAM-152).
struct NjunisIntegrationCard: View {
  let model: NjunisIntegrationModel
  var compact = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 10) {
        statusDot
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text("Njunis")
              .font(.headline)
            if let version = model.progress?.version {
              Text(verbatim: "v\(version)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
          Text(verbatim: statusSummary)
            .font(.caption)
            .foregroundStyle(statusColor)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("workspace.njunis.status")
        }
        Spacer(minLength: 8)
        if model.isBusy || model.isLoading {
          ProgressView().controlSize(.small)
        }
      }

      if let error = model.errorMessage {
        Text(verbatim: error)
          .font(.caption)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("workspace.njunis.error")
      }

      actionControls

      if !compact {
        Text(
          "Downloads the notarized release from releases.njunis.app, verifies SHA-256 and Hardmax AS Developer ID "
            + "(QS22KUQ4QT), then opens Njunis so you confirm capture setup yourself."
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(14)
    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.njunis.card")
  }

  private var statusDot: some View {
    Circle()
      .fill(dotColor)
      .frame(width: 9, height: 9)
      .accessibilityHidden(true)
  }

  private var dotColor: Color {
    switch model.progress?.phase {
    case .connected: .green
    case .checking, .downloading, .verifying, .installing, .awaitingSetup: .orange
    case .failed: .red
    default: .secondary.opacity(0.6)
    }
  }

  private var statusColor: Color {
    switch model.progress?.phase {
    case .connected: .green
    case .failed: .red
    default: .secondary
    }
  }

  private var statusSummary: String {
    if !model.hostBinaryAvailable {
      return "Install or enable the local Tamok host to connect Njunis."
    }
    if let message = model.progress?.message, !message.isEmpty {
      return message
    }
    if model.isLoading {
      return "Checking Njunis on this Mac…"
    }
    return "Optional time tracking and billable earnings for coding agents."
  }

  @ViewBuilder
  private var actionControls: some View {
    let phase = model.progress?.phase ?? .idle
    HStack(spacing: 10) {
      switch phase {
      case .connected:
        Label("Connected", systemImage: "checkmark.circle.fill")
          .font(.callout.weight(.semibold))
          .foregroundStyle(.green)
        if !compact {
          Spacer()
          Button("Open Njunis Setup") {
            Task { await model.openSetup() }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("workspace.njunis.openSetup")
        }
      case .awaitingSetup:
        Button("Reopen Njunis Setup") {
          Task { await model.openSetup() }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("workspace.njunis.reopenSetup")
        Button("Check Status") {
          Task { await model.refresh() }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("workspace.njunis.refresh")
      case .checking, .downloading, .verifying, .installing:
        let stepLabel = progressStepLabel(phase)
        if statusSummary != stepLabel {
          Text(verbatim: stepLabel)
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
        }
      case .unsupported:
        EmptyView()
      default:
        Button(model.progress?.appInstalled == true ? "Set Up Njunis" : "Install & Connect Njunis") {
          model.startInstall()
        }
        .buttonStyle(.borderedProminent)
        .disabled(!model.hostBinaryAvailable || model.isBusy)
        .accessibilityIdentifier("workspace.njunis.install")
      }
    }
  }

  private func progressStepLabel(_ phase: NjunisInstallProgress.Phase) -> String {
    switch phase {
    case .checking: "Checking latest release…"
    case .downloading: "Downloading verified DMG…"
    case .verifying: "Verifying signature and notarization…"
    case .installing: "Copying Njunis.app to Applications…"
    default: "Working…"
    }
  }
}

/// Dedicated Integrations tab in Workspace Settings (⌘,) so Njunis is always reachable even if skipped in onboarding.
struct WorkspaceIntegrationsSettingsView: View {
  let njunis: NjunisIntegrationModel

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Integrations")
          .font(.title3.weight(.semibold))
        Text("Tamok never assumes optional companion apps are installed.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      NjunisIntegrationCard(model: njunis)

      if let progress = njunis.progress, progress.appInstalled || progress.daemonReachable {
        Toggle(
          "Show Njunis earnings in Tamok",
          isOn: Binding(
            get: { progress.integrationEnabled },
            set: { enabled in Task { await njunis.setEnabled(enabled) } }
          )
        )
        .disabled(njunis.isBusy)
        .accessibilityIdentifier("workspace.njunis.toggle")

        Text("Changes take effect after restarting tamok-host if it is already running.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Spacer(minLength: 0)
    }
    .padding(20)
    .task {
      await njunis.refresh()
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.settings.integrations")
  }
}
