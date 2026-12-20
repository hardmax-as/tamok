import SwiftUI
import TamokClient
import UIKit

/// 1. What Tamok is, over the valley.
struct WelcomeStep: View {
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      if !typeSize.isAccessibilitySize {
        Spacer(minLength: 120)
      }
      Wordmark(size: 56)
      Text("Your coding agents, in your pocket.")
        .font(.hanken(.largeTitle, weight: .bold))
        .foregroundStyle(Palette.ink)
        .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 12) {
        point("bell.badge", "Know the moment an agent needs you.")
        point("text.bubble", "Read what it did and reply from the phone.")
        point("lock", "Only your own Mac, over your Tailscale network. Tamok types into a session only when you tap.")
      }
      .padding(16)
      .glassSurface()
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("onboarding-welcome")
  }

  private func point(_ symbol: String, _ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Image(systemName: symbol)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .frame(width: 22)
        .accessibilityHidden(true)
      Text(verbatim: text)
        .font(.hanken(.callout))
        .foregroundStyle(Palette.ink)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// 2. Set up the Mac: Tamok Workspace bundles the host (TAM-129). Its Local Host Setup sheet shows the Tailscale and
/// pairing commands with this Mac's own port and paths, so the phone names the steps rather than commands.
struct InstallStep: View {
  @Bindable var onboarding: OnboardingModel

  static let steps = """
  1. Install Tamok Workspace on your Mac (macOS 26+) and open it.
  2. Choose Tamok Workspace › Local Host Setup… and Enable Host.
  3. Click Publish on Tailscale & Show QR (uses your free Tailscale account with MagicDNS + HTTPS).
  """

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      StepTitle(
        title: "Set up your Mac",
        message: """
        Tamok Workspace runs a small host on your Mac that reads your agents' sessions. Tailscale must be signed in \
        on the Mac and on this iPhone, in the same tailnet.
        """
      )
      Text(Self.steps)
        .font(.hanken(.subheadline))
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .cardBackground(radius: 14, border: Palette.controlBorder)
        .accessibilityIdentifier("install-steps")
      VStack(alignment: .leading, spacing: 10) {
        Text("Your Mac's address")
          .font(.hanken(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.ink)
        TextField("https://mac.tailnet.ts.net:8443", text: $onboarding.hostInput)
          .textContentType(.URL)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .font(.hanken(.body))
          .padding(.horizontal, 16)
          .padding(.vertical, 14)
          .cardBackground(radius: 14, border: Palette.controlBorder)
          .accessibilityIdentifier("install-host-field")
        reachability
      }
    }
    .onAppear { onboarding.restartWaiting() }
  }

  private var reachability: some View {
    HStack(spacing: 8) {
      switch onboarding.reachability {
      case .idle:
        Text("Scan the QR code from Local Host Setup, or enter your Mac's address to check it.")
          .foregroundStyle(Palette.inkSecondary)
      case .waiting:
        ProgressView().controlSize(.small)
        Text("Waiting for your Mac…")
          .foregroundStyle(Palette.inkSecondary)
      case .reachable:
        Circle().fill(Palette.edgeWorking).frame(width: 8, height: 8)
        Text("Found tamok-host")
          .foregroundStyle(Palette.working)
      }
    }
    .font(.hanken(.footnote, weight: .semibold))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("host-reachability")
  }
}

/// 3. Pair: a QR code from `tamok-host pair`, or the address and the one-time code typed in.
struct PairStep: View {
  @Environment(AppModel.self) private var model
  @Bindable var onboarding: OnboardingModel
  @State private var scanning = false
  @FocusState private var field: Field?

  enum Field {
    case host
    case code
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      StepTitle(
        title: "Pair with your Mac",
        message: """
        In Tamok Workspace on your Mac, open Local Host Setup and click Publish on Tailscale & Show QR (or Pair iPhone \
        (QR)…), then scan the code below.
        """
      )
      if !onboarding.usesDemoHost, PairingScanner.isSupported {
        Button {
          scanning = true
        } label: {
          Label("Scan the QR code", systemImage: "qrcode.viewfinder")
        }
        .buttonStyle(.pill(.secondary))
        .accessibilityIdentifier("pair-scan")
      }
      fields
      message
    }
    .sheet(isPresented: $scanning) {
      PairingScannerSheet { text in
        guard onboarding.useScanned(text) else { return false }
        Task { await pairAfterScan() }
        return true
      }
    }
  }

  private var fields: some View {
    VStack(spacing: 0) {
      TextField("https://mac.tailnet.ts.net:8443", text: $onboarding.hostInput)
        .textContentType(.URL)
        .keyboardType(.URL)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .focused($field, equals: .host)
        .submitLabel(.next)
        .onSubmit { field = .code }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .accessibilityIdentifier("pair-host-field")
      Palette.hairline.frame(height: 1).padding(.leading, 16)
      TextField("Pairing code", text: $onboarding.code)
        .textInputAutocapitalization(.characters)
        .autocorrectionDisabled()
        .focused($field, equals: .code)
        .submitLabel(.go)
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .accessibilityIdentifier("pair-code-field")
    }
    .font(.hanken(.body))
    .foregroundStyle(Palette.ink)
    .cardBackground()
  }

  @ViewBuilder private var message: some View {
    if let error = model.pairingError {
      Text(verbatim: error)
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.failed)
        .accessibilityIdentifier("pair-error")
    } else {
      Text("The code works once and expires after 10 minutes.")
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.inkSecondary)
    }
  }

  /// A scanned code pairs at once: both fields came from the Mac.
  private func pairAfterScan() async {
    guard !onboarding.usesDemoHost else {
      model.startDemo(keepOnboarding: true)
      onboarding.advance()
      return
    }
    await model.pair(hostInput: onboarding.hostInput, code: onboarding.code)
    if model.pairingError == nil, model.isPaired {
      onboarding.advance()
    }
  }
}
