import SwiftUI
import TamokProtocol

/// First-run welcome sheet letting new users confirm the default Tamokdalen + Subtle Step look and optionally
/// connect Njunis (TAM-266, TAM-152).
struct WorkspaceOnboardingSheet: View {
  enum Step {
    case appearance
    case njunis
  }

  @Bindable var appearance: WorkspaceAppearanceStore
  var njunis: NjunisIntegrationModel?
  var onPairPhone: (() -> Void)?
  let finish: () -> Void
  @State private var step: Step = .appearance

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .firstTextBaseline) {
        WorkspaceWordmark(size: 26)
        Spacer()
        Text(step == .appearance ? "Workspace" : "Optional")
          .font(.subheadline.weight(.medium))
          .foregroundStyle(.secondary)
      }
      if step == .appearance {
        appearanceStepContent
      } else if let njunis {
        njunisStepContent(njunis)
      }
    }
    .padding(24)
    .frame(width: 560)
    .preferredColorScheme(appearance.preferredColorScheme)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.onboarding")
    .task {
      await njunis?.refresh()
    }
    .onDisappear {
      njunis?.cancel()
    }
  }

  @ViewBuilder
  private var appearanceStepContent: some View {
    Text("Choose your backdrop and Liquid Glass chrome. You can change this anytime in Settings (⌘,).")
      .font(.callout)
      .foregroundStyle(.secondary)
    WorkspaceAppearancePicker(appearance: appearance, showsToolbarCustomization: false)
    HStack {
      if !appearance.isDefault {
        Button("Reset to Default") { appearance.resetDefaults() }
          .accessibilityIdentifier("workspace.onboarding.reset")
      }
      if let onPairPhone {
        Button {
          appearance.completeOnboarding()
          finish()
          onPairPhone()
        } label: {
          Label("Pair iPhone via QR…", systemImage: "qrcode")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("workspace.onboarding.pairPhone")
      }
      Spacer()
      Button("Continue") {
        if njunis?.shouldOfferInOnboarding == true {
          step = .njunis
        } else {
          appearance.completeOnboarding()
          finish()
        }
      }
      .help("Continue with \(appearance.selectionSummary)")
      .keyboardShortcut(.defaultAction)
      .buttonStyle(.borderedProminent)
      .accessibilityIdentifier("workspace.onboarding.continue")
    }
  }

  @ViewBuilder
  private func njunisStepContent(_ njunis: NjunisIntegrationModel) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Do you bill agent time to clients?")
        .font(.title3.weight(.semibold))
      Text(
        "Njunis is a separate local-first macOS app by Hardmax AS that turns coding-agent sessions into "
          + "billable hours. Tamok never requires it — skip this or set it up anytime in Settings › Integrations."
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }

    NjunisIntegrationCard(model: njunis)

    HStack {
      Button("Back") { step = .appearance }
        .accessibilityIdentifier("workspace.onboarding.njunis.back")
      Spacer()
      if njunis.progress?.phase == .connected {
        Button("Done") {
          appearance.completeOnboarding()
          finish()
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("workspace.onboarding.njunis.done")
      } else {
        Button("Not now") {
          njunis.dismissOnboarding()
          appearance.completeOnboarding()
          finish()
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("workspace.onboarding.njunis.skip")
        if njunis.progress?.phase == .awaitingSetup {
          Button("Finish") {
            appearance.completeOnboarding()
            finish()
          }
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("workspace.onboarding.njunis.finish")
        }
      }
    }
  }
}
