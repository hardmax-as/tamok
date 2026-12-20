import AppKit
import SwiftUI
import TamokProtocol

/// In-app 1-click Tailscale Serve publish and graphical QR code pairing inside Local Host Setup.
struct HostPairingQRPanel: View {
  let check: PhoneSetupCheck
  let helper: URL
  let dataDirectory: URL
  let tailscale: String?
  var autoShowQR = false
  let onRoutePublished: () -> Void

  @State private var payload: HostPairingQRPayload?
  @State private var qrImage: CGImage?
  @State private var busy = false
  @State private var pendingAutoMint = false
  @State private var errorMessage: String?
  @State private var copiedLink = false
  @State private var showTerminalCommand = false

  var body: some View {
    let commands = HostPairingCommands(helper: helper, dataDirectory: dataDirectory, tailscale: tailscale)
    VStack(alignment: .leading, spacing: 10) {
      actionControls
      if let errorMessage {
        Text(verbatim: errorMessage)
          .font(.caption)
          .foregroundStyle(.red)
      }
      if let payload {
        qrCard(payload)
      }
      if let step = commands.next(after: check) {
        DisclosureGroup("Or run in Terminal", isExpanded: $showTerminalCommand) {
          terminalCommandRow(title: step.title, command: step.command)
            .padding(.top, 4)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("host.setup.qrPanel")
    .task(id: check) {
      guard case let .matching(route) = check,
            payload == nil,
            !busy,
            autoShowQR || pendingAutoMint
      else { return }
      pendingAutoMint = false
      await mintCode(for: route.url)
    }
  }

  @ViewBuilder
  private var actionControls: some View {
    switch check {
    case .missingRoute, .staleRoute:
      HStack(spacing: 8) {
        Button {
          Task { await publishRoute() }
        } label: {
          let isStale = if case .staleRoute = check {
            true
          } else {
            false
          }
          Label(
            isStale ? "Update Route & Show QR" : "Publish on Tailscale & Show QR",
            systemImage: "qrcode"
          )
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(busy)
        .accessibilityIdentifier("host.setup.publishRoute")
        if busy {
          ProgressView().controlSize(.small)
        }
      }
    case let .matching(route):
      HStack(spacing: 8) {
        Button {
          Task { await mintCode(for: route.url) }
        } label: {
          Label(
            payload == nil ? "Show Pairing QR Code" : "New Pairing Code",
            systemImage: "qrcode"
          )
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(busy)
        .accessibilityIdentifier("host.setup.showQR")
        if busy {
          ProgressView().controlSize(.small)
        }
      }
    case .missing:
      helperLinkButton(
        title: "Install Tailscale…",
        systemImage: "arrow.down.circle",
        url: URL(string: "https://tailscale.com/download/mac"),
        identifier: "host.setup.installTailscale"
      )
    case .unavailable, .login, .offline:
      Button {
        openTailscaleApp()
      } label: {
        Label("Open Tailscale", systemImage: "network")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityIdentifier("host.setup.openTailscale")
    case .approval:
      helperLinkButton(
        title: "Enable HTTPS in Tailscale Admin…",
        systemImage: "lock.shield",
        url: URL(string: "https://login.tailscale.com/admin/dns"),
        identifier: "host.setup.tailscaleAdmin"
      )
    default:
      EmptyView()
    }
  }

  @ViewBuilder
  private func helperLinkButton(title: String, systemImage: String, url: URL?, identifier: String) -> some View {
    if let url {
      Button {
        NSWorkspace.shared.open(url)
      } label: {
        Label(title, systemImage: systemImage)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityIdentifier(identifier)
    }
  }

  private func openTailscaleApp() {
    if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.tailscale.ipn.macos")
      ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.tailscale.ipn.macsys")
    {
      NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    } else if let url = URL(string: "https://tailscale.com/download/mac") {
      NSWorkspace.shared.open(url)
    }
  }

  private func qrCard(_ payload: HostPairingQRPayload) -> some View {
    HStack(alignment: .top, spacing: 14) {
      if let qrImage {
        Image(decorative: qrImage, scale: 1)
          .interpolation(.none)
          .resizable()
          .scaledToFit()
          .frame(width: 152, height: 152)
          .padding(10)
          .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          .accessibilityLabel("iPhone pairing QR code")
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("Scan with Tamok on iPhone")
          .font(.subheadline.weight(.semibold))
        Text(verbatim: payload.formattedCode)
          .font(.title3.monospaced().weight(.semibold))
          .textSelection(.enabled)
        Text(verbatim: payload.hostURL)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
        if let note = payload.expiresNote {
          Text(verbatim: note)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 8) {
          Button(copiedLink ? "Copied" : "Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(payload.link.string, forType: .string)
            copiedLink = true
          }
          .controlSize(.small)
          .accessibilityIdentifier("host.setup.copyPairingLink")
        }
        .padding(.top, 2)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(12)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func terminalCommandRow(title: String, command: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: title).font(.caption.bold())
      HStack(alignment: .top) {
        Text(verbatim: command)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button("Copy") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(command, forType: .string)
        }
        .controlSize(.small)
      }
    }
    .padding(8)
    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
  }

  private func mintCode(for routeURL: String) async {
    busy = true
    errorMessage = nil
    copiedLink = false
    defer { busy = false }
    switch await HostPairingRunner.createPairingCode(
      helper: helper,
      dataDirectory: dataDirectory,
      routeURL: routeURL,
      tailscale: tailscale
    ) {
    case let .paired(created):
      payload = created
      qrImage = HostPairingQRRenderer.render(created.link.string, dimension: 240)
    case let .failed(reason):
      errorMessage = reason
    }
  }

  private func publishRoute() async {
    busy = true
    errorMessage = nil
    defer { busy = false }
    switch await HostPairingRunner.publishRoute(
      helper: helper,
      dataDirectory: dataDirectory,
      tailscale: tailscale
    ) {
    case .published:
      pendingAutoMint = true
      onRoutePublished()
    case let .failed(reason):
      errorMessage = reason
    }
  }
}

struct PhoneSetupStatus: View {
  struct Result: Equatable {
    var check: PhoneSetupCheck
    var tailscale: String?
  }

  let port: Int
  let helper: URL
  let dataDirectory: URL
  var autoShowQR = false
  @State private var result: Result?
  @State private var checking = false

  init(port: Int, helper: URL, dataDirectory: URL, result: Result? = nil, autoShowQR: Bool = false) {
    self.port = port
    self.helper = helper
    self.dataDirectory = dataDirectory
    self.autoShowQR = autoShowQR
    _result = State(initialValue: result)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text("iPhone Pairing").font(.headline)
        Spacer()
        Button(result == nil ? "Check iPhone Setup…" : "Recheck") {
          checking = true
        }
        .controlSize(.small)
        .disabled(checking)
      }
      if checking, result == nil {
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Text("Checking Tailscale & HTTPS route…").font(.caption).foregroundStyle(.secondary)
        }
      }
      if let result {
        Text(result.check.message)
          .font(.caption)
          .fixedSize(horizontal: false, vertical: true)
        HostPairingQRPanel(
          check: result.check,
          helper: helper,
          dataDirectory: dataDirectory,
          tailscale: result.tailscale,
          autoShowQR: autoShowQR,
          onRoutePublished: { checking = true }
        )
      }
    }
    .task {
      if result == nil {
        checking = true
      }
    }
    .task(id: checking) {
      guard checking else { return }
      var recorded = ServeRoute.recorded(in: dataDirectory)
      if let route = recorded, await PhoneSetupCheck.checkRecorded(route, dataDirectory: dataDirectory) == false {
        recorded = nil
      }
      let check = await PhoneSetupCheck.inspect(port: port, recorded: recorded)
      result = Result(check: check, tailscale: PhoneSetupCheck.tailscaleCLI())
      checking = false
    }
  }
}
