import SwiftUI
import TamokClient
import TamokProtocol

/// First launch while no Mac is paired (TAM-50): welcome, install the host, pair (QR code or code),
/// notifications, your tools, the Today card's page. The demo stays one tap away on the first page. Settings →
/// "Pair another Mac" shows it again from the install step.
struct OnboardingView: View {
  @Environment(AppModel.self) private var model
  @Environment(PushCoordinator.self) private var push
  @AppStorage("njunisInvitationHidden") private var njunisHidden = false
  @State private var onboarding: OnboardingModel
  @State private var njunisSettings: HostSettingsModel?
  private let close: (() -> Void)?

  init(
    start: OnboardingStep,
    usesDemoHost: Bool = OnboardingModel.demoFromDefaults(),
    close: (() -> Void)? = nil
  ) {
    _onboarding = State(initialValue: OnboardingModel(start: start, usesDemoHost: usesDemoHost))
    self.close = close
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 24) {
            if onboarding.step != .welcome {
              header
            }
            content
          }
          .padding(.horizontal, 20)
          .padding(.top, onboarding.step == .welcome ? 0 : 12)
          .padding(.bottom, 24)
          .frame(maxWidth: 560)
          .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        footer
      }
      .background { background }
      .navigationTitle(close == nil ? "" : "Demo onboarding")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if let close {
          ToolbarItem(placement: .cancellationAction) {
            Button("Close", action: close)
              .accessibilityIdentifier("onboarding-demo-close")
          }
        } else if onboarding.start != .welcome, onboarding.step.rawValue <= OnboardingStep.pair.rawValue {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { model.cancelOnboarding() }
              .accessibilityIdentifier("onboarding-cancel")
          }
        }
      }
      .toolbarBackground(.hidden, for: .navigationBar)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("onboarding")
    .onDisappear { onboarding.stop() }
  }

  @ViewBuilder private var background: some View {
    if onboarding.step == .welcome {
      GeometryReader { proxy in
        TamokdalBackdrop(width: proxy.size.width)
      }
      .ignoresSafeArea()
    } else {
      Palette.page.ignoresSafeArea()
    }
  }

  private var visibleSteps: [OnboardingStep] {
    onboarding.steps.filter { step in
      step != .welcome && (step != .njunis || shouldShowNjunisStep)
    }
  }

  private var shouldShowNjunisStep: Bool {
    if onboarding.step == .njunis || onboarding.start == .njunis {
      return true
    }
    guard !njunisHidden, onboardingStore.hostSettings?.njunisInstallSupported == true else {
      return false
    }
    return onboardingStore.hostSettings?.tools.first { $0.id == "njunis" }?.state != .connected
  }

  private var activeNjunisSettings: HostSettingsModel {
    if let existing = njunisSettings, existing.store === onboardingStore {
      return existing
    }
    return HostSettingsModel(store: onboardingStore, client: model.onboardingHost?.client)
  }

  private var header: some View {
    HStack(alignment: .center) {
      Wordmark(size: 26)
      Spacer()
      StepDots(steps: visibleSteps, current: onboarding.step)
    }
  }

  @ViewBuilder private var content: some View {
    switch onboarding.step {
    case .welcome:
      WelcomeStep()
    case .install:
      InstallStep(onboarding: onboarding)
    case .pair:
      PairStep(onboarding: onboarding)
    case .notifications:
      NotificationsStep(store: onboardingStore, client: model.onboardingHost?.client, push: push)
        .id(ObjectIdentifier(onboardingStore))
    case .tools:
      ToolsStep(store: onboardingStore, client: model.onboardingHost?.client)
        .id(ObjectIdentifier(onboardingStore))
    case .today:
      TodayStep()
    case .njunis:
      NjunisOnboardingStep(settings: activeNjunisSettings)
        .id(ObjectIdentifier(onboardingStore))
        .onAppear {
          if njunisSettings?.store !== onboardingStore {
            njunisSettings = HostSettingsModel(store: onboardingStore, client: model.onboardingHost?.client)
          }
        }
    }
  }

  /// The machine just paired (TAM-55): its settings and tools are what the last steps show. Before pairing, an
  /// empty store.
  private var onboardingStore: HostStore {
    model.onboardingHost?.store ?? Self.noHost
  }

  private static let noHost = HostStore()

  // MARK: Footer

  private var footer: some View {
    VStack(spacing: 10) {
      primaryButton
      secondaryButton
    }
    .padding(.horizontal, 20)
    .padding(.top, 12)
    .padding(.bottom, 8)
    .frame(maxWidth: 560)
    .frame(maxWidth: .infinity)
    .background(Palette.page.opacity(onboarding.step == .welcome ? 0 : 0.96))
  }

  @ViewBuilder private var primaryButton: some View {
    switch onboarding.step {
    case .welcome:
      Button("Get started") { onboarding.advance() }
        .buttonStyle(.pill)
        .accessibilityIdentifier("onboarding-continue")
    case .install:
      Button("Continue") { onboarding.advance() }
        .buttonStyle(.pill)
        .disabled(onboarding.reachability != .reachable)
        .accessibilityIdentifier("onboarding-continue")
    case .pair:
      Button(action: pair) {
        HStack(spacing: 10) {
          Text(model.pairingError == nil ? "Pair with Mac" : "Retry pairing")
          if model.isPairing {
            ProgressView().tint(Palette.onInk)
          }
        }
      }
      .buttonStyle(.pill)
      .disabled(!canPair)
      .accessibilityIdentifier("pair-button")
    case .notifications:
      Button("Continue") {
        push.dismissExplanation()
        onboarding.advance()
      }
      .buttonStyle(.pill)
      .accessibilityIdentifier("onboarding-continue")
    case .tools:
      Button("Continue") { onboarding.advance() }
        .buttonStyle(.pill)
        .accessibilityIdentifier("onboarding-continue")
    case .today:
      if shouldShowNjunisStep {
        Button("Continue") { onboarding.advance() }
          .buttonStyle(.pill)
          .accessibilityIdentifier("onboarding-continue")
      } else {
        Button("Done") {
          push.dismissExplanation()
          model.finishOnboarding()
        }
        .buttonStyle(.pill)
        .accessibilityIdentifier("onboarding-done")
      }
    case .njunis:
      let phase = onboardingStore.njunisInstallProgress?.phase
      if phase == .connected || phase == .awaitingSetup || phase == .unsupported {
        Button("Done") {
          push.dismissExplanation()
          model.finishOnboarding()
        }
        .buttonStyle(.pill)
        .accessibilityIdentifier("onboarding-done")
      } else {
        Button("Install & connect on Mac") {
          let settingsModel = activeNjunisSettings
          njunisSettings = settingsModel
          Task { await settingsModel.installNjunis() }
        }
        .buttonStyle(.pill)
        .disabled(activeNjunisSettings.isInstallingNjunis || onboardingStore.njunisInstallProgress?
          .isInProgress == true)
        .accessibilityIdentifier("onboarding-njunis-install")
      }
    }
  }

  @ViewBuilder private var secondaryButton: some View {
    switch onboarding.step {
    case .welcome:
      Button {
        model.startDemo()
      } label: {
        Label("Try the demo", systemImage: "play.circle")
      }
      .buttonStyle(.pill(.secondary))
      .accessibilityIdentifier("try-demo-button")
    case .install:
      TextButton(title: "I have a pairing code") { onboarding.go(to: .pair) }
        .accessibilityIdentifier("onboarding-skip-to-pair")
    case .pair:
      TextButton(title: "Back") { onboarding.back() }
        .accessibilityIdentifier("onboarding-back")
    case .njunis:
      if onboardingStore.njunisInstallProgress?.phase != .connected {
        TextButton(title: "Not now") {
          njunisHidden = true
          push.dismissExplanation()
          model.finishOnboarding()
        }
        .accessibilityIdentifier("onboarding-njunis-skip")
      }
    case .notifications, .tools, .today:
      EmptyView()
    }
  }

  private var canPair: Bool {
    onboarding.usesDemoHost ? !onboarding.code.isEmpty
      : !model.isPairing && !onboarding.hostInput.isEmpty && !onboarding.code.isEmpty
  }

  private func pair() {
    guard canPair else { return }
    if onboarding.usesDemoHost {
      model.startDemo(keepOnboarding: true)
      onboarding.advance()
      return
    }
    Task {
      await model.pair(hostInput: onboarding.hostInput, code: onboarding.code)
      if model.pairingError == nil, model.isPaired {
        onboarding.advance()
      }
    }
  }
}

/// Page dots for the steps after the welcome.
private struct StepDots: View {
  let steps: [OnboardingStep]
  let current: OnboardingStep

  var body: some View {
    HStack(spacing: 6) {
      ForEach(steps, id: \.self) { step in
        Capsule()
          .fill(step == current ? Palette.ink : Palette.inkTertiary)
          .frame(width: step == current ? 18 : 6, height: 6)
      }
    }
    .animation(.easeOut(duration: 0.2), value: current)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Step \((steps.firstIndex(of: current) ?? 0) + 1) of \(steps.count)")
    .accessibilityIdentifier("onboarding-step-\(current.id)")
  }
}

/// A plain text button in the footer (Back, I have a pairing code).
struct TextButton: View {
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(.hanken(.body, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}

/// A step's title and one line of explanation.
struct StepTitle: View {
  let title: String
  let message: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: title)
        .font(.hanken(.title, weight: .bold))
        .foregroundStyle(Palette.ink)
        .accessibilityAddTraits(.isHeader)
      Text(verbatim: message)
        .font(.hanken(.callout))
        .foregroundStyle(Palette.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
