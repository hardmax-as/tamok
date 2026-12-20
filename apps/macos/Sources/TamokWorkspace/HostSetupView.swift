import AppKit
import ServiceManagement
import SwiftUI
import TamokProtocol

struct HostServiceActions {
  var status: () -> SMAppService.Status
  var register: () throws -> Void
  var unregister: () async throws -> Void
  var conflict: () async -> String?
  var healthyPort: () async -> Int?
}

extension HostServiceActions {
  init(installation: BundledHostInstallation) {
    let service = SMAppService.agent(plistName: installation.label + ".plist")
    status = { installation.installedInApplications ? service.status : .notRegistered }
    register = { try service.register() }
    unregister = { try await service.unregister() }
    conflict = { await installation.enableConflict() }
    healthyPort = { await installation.healthyPort() }
  }
}

@Observable
final class HostSetup {
  enum State: Equatable {
    case checking, disabled, approval, waiting, unavailable
    case conflict(String), healthy(Int)

    var message: String {
      switch self {
      case .checking: "Checking the local host…"
      case .disabled: "The local host is disabled."
      case .approval: "Allow Tamok Workspace under Login Items & Extensions in System Settings."
      case .waiting: "Enabled. Waiting for the host to respond. If this persists, disable and enable it again."
      case .unavailable: "macOS cannot find the bundled service. Reopen the installed copy of Workspace."
      case let .conflict(reason): reason
      case let .healthy(port): "The host is healthy on 127.0.0.1:\(port)."
      }
    }

    var canDisable: Bool {
      switch self {
      case .approval, .waiting, .healthy: true
      default: false
      }
    }
  }

  private let service: HostServiceActions
  private(set) var state = State.checking
  private(set) var busy = false
  private(set) var errorMessage: String?

  init(service: HostServiceActions) {
    self.service = service
  }

  func refresh() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    await readStatus()
  }

  func enable() async {
    guard !busy, state == .disabled else { return }
    busy = true
    defer { busy = false }
    errorMessage = nil
    await readStatus()
    if state == .disabled, service.status() == .notRegistered {
      do { try service.register() } catch {
        if ![.enabled, .requiresApproval].contains(service.status()) {
          errorMessage = "macOS could not enable the host. Check Login Items & Extensions and retry."
        }
      }
    }
    await readStatus()
  }

  func disable() async {
    guard !busy, state.canDisable else { return }
    busy = true
    defer { busy = false }
    errorMessage = nil
    let status = service.status()
    if status == .enabled || status == .requiresApproval {
      do { try await service.unregister() } catch {
        if service.status() != .notRegistered {
          errorMessage = "macOS could not disable the host. Refresh its status and retry."
        }
      }
    }
    await readStatus()
  }

  private func readStatus() async {
    switch service.status() {
    case .notRegistered:
      state = await service.conflict().map(State.conflict) ?? .disabled
    case .enabled:
      state = await service.healthyPort().map(State.healthy) ?? .waiting
    case .requiresApproval:
      state = .approval
    default:
      state = await service.conflict().map(State.conflict) ?? .unavailable
    }
  }
}

@Observable
final class HostKeepAwakeSettings {
  private let readMode: () -> KeepAwakeMode
  private let writeMode: @Sendable (KeepAwakeMode) async -> Bool
  private(set) var mode: KeepAwakeMode
  private(set) var saving = false
  private(set) var errorMessage: String?

  init(
    readMode: @escaping () -> KeepAwakeMode,
    writeMode: @escaping @Sendable (KeepAwakeMode) async -> Bool
  ) {
    self.readMode = readMode
    self.writeMode = writeMode
    mode = readMode()
  }

  convenience init(helper: URL, dataDirectory: URL) {
    self.init(
      readMode: { Self.loadFromConfig(in: dataDirectory) },
      writeMode: { mode in await Self.applyViaHelper(helper, dataDirectory: dataDirectory, mode: mode) }
    )
  }

  func reload() {
    guard !saving else { return }
    mode = readMode()
  }

  func select(_ next: KeepAwakeMode) async {
    guard next != mode, !saving else { return }
    let previous = mode
    mode = next
    saving = true
    errorMessage = nil
    defer { saving = false }
    if await !writeMode(next) {
      mode = previous
      errorMessage = "Could not save Keep Awake mode."
    }
  }

  static func loadFromConfig(in directory: URL) -> KeepAwakeMode {
    let url = directory.appending(path: "config.json")
    guard let data = try? Data(contentsOf: url),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let raw = object[HostSettingKey.keepAwakeMode] as? String,
          let mode = KeepAwakeMode(rawValue: raw)
    else { return .off }
    return mode
  }

  @concurrent private static func applyViaHelper(
    _ helper: URL, dataDirectory: URL, mode: KeepAwakeMode
  ) async -> Bool {
    var env = ProcessInfo.processInfo.environment
    env["TAMOK_DATA_DIR"] = dataDirectory.path
    return LocalCommand.read(helper.path, ["keep-awake", mode.rawValue], environment: env, timeout: .seconds(5)) != nil
  }
}

struct HostSetupView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var showsModels = false
  @State private var showsAutomations = false
  @State private var setup: HostSetup
  @State private var keepAwake: HostKeepAwakeSettings
  /// The route the host created itself (`serve-route.json`), read again on every refresh.
  @State private var recorded: ServeRoute?
  private let helper: URL
  private let dataDirectory: URL
  private let check: PhoneSetupStatus.Result?
  private let autoShowQR: Bool

  init(installation: BundledHostInstallation, autoShowQR: Bool = false) {
    self.init(
      setup: HostSetup(service: HostServiceActions(installation: installation)),
      helper: installation.helper, dataDirectory: installation.dataDirectory, autoShowQR: autoShowQR
    )
  }

  /// For rendering the sheet in a known state (tests and the tester guide's images).
  init(
    setup: HostSetup, helper: URL, dataDirectory: URL, check: PhoneSetupStatus.Result? = nil,
    keepAwake: HostKeepAwakeSettings? = nil, autoShowQR: Bool = false
  ) {
    _setup = State(initialValue: setup)
    _keepAwake = State(initialValue: keepAwake ?? HostKeepAwakeSettings(helper: helper, dataDirectory: dataDirectory))
    _recorded = State(initialValue: ServeRoute.recorded(in: dataDirectory))
    self.helper = helper
    self.dataDirectory = dataDirectory
    self.check = check
    self.autoShowQR = autoShowQR
  }

  private var isHealthy: Bool {
    if case .healthy = setup.state {
      return true
    }
    return false
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Local Host Setup").font(.title2.bold())
      Text("The host observes supported sessions after Workspace quits. Disabling it keeps its data.")
        .fixedSize(horizontal: false, vertical: true)
      Text(setup.state.message)
        .fixedSize(horizontal: false, vertical: true)
      if let message = setup.errorMessage {
        Text(message).foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
      VStack(alignment: .leading, spacing: 6) {
        Picker("Keep Mac Awake", selection: Binding(
          get: { keepAwake.mode },
          set: { mode in Task { await keepAwake.select(mode) } }
        )) {
          ForEach(KeepAwakeMode.allCases, id: \.self) { mode in
            Text(verbatim: mode.title).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .disabled(!isHealthy || keepAwake.saving)
        Text(
          isHealthy
            ? "Your display can still lock and sleep while the Mac and coding agents stay awake."
            : "Enable the bundled host above to manage host-level Keep Awake and Automations here."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        if let message = keepAwake.errorMessage {
          Text(message).font(.caption).foregroundStyle(.red)
        }
      }
      DisclosureGroup("Local models", isExpanded: $showsModels) {
        if showsModels {
          BundledLocalModels(helper: helper)
        }
      }
      if setup.state == .approval {
        Button("Open Login Items & Extensions") { SMAppService.openSystemSettingsLoginItems() }
      }
      if case let .healthy(port) = setup.state {
        PhoneSetupStatus(
          port: port, helper: helper, dataDirectory: dataDirectory, result: check, autoShowQR: autoShowQR
        )
        .id(port)
      }
      if let recorded {
        RemoveRouteStatus(route: recorded, helper: helper, dataDirectory: dataDirectory)
          .id("\(recorded.url) \(recorded.target)")
      }
      HStack {
        if setup.state.canDisable {
          Button("Disable Host") { Task { await setup.disable() } }
        } else {
          Button("Enable Host") { Task { await setup.enable() } }.disabled(setup.state != .disabled)
        }
        Button("Refresh") {
          Task {
            await setup.refresh()
            keepAwake.reload()
          }
        }
        Button("Automations…") { showsAutomations = true }
          .disabled(!isHealthy)
          .accessibilityIdentifier("host.setup.automations")
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .disabled(setup.busy)
    }
    .padding(24)
    .frame(width: 520)
    .sheet(isPresented: $showsAutomations) {
      AutomationsSheet(helper: helper, dataDirectory: dataDirectory)
    }
    .task {
      await setup.refresh()
      keepAwake.reload()
    }
    .onChange(of: isHealthy) {
      keepAwake.reload()
    }
    .task {
      // The user runs `serve-route` in Terminal while the sheet is open.
      while !Task.isCancelled {
        recorded = ServeRoute.recorded(in: dataDirectory)
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
      }
    }
    .task(id: setup.state.canDisable) {
      guard setup.state.canDisable else { return }
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        await setup.refresh()
      }
    }
  }
}

/// Removing the Serve route the host created: the command shows only after the route is read again and found exactly
/// as recorded, and the command itself checks again before it removes anything.
private struct RemoveRouteStatus: View {
  let route: ServeRoute
  let helper: URL
  let dataDirectory: URL
  @State private var intact: Bool?
  @State private var checked = false
  @State private var checking = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button("Remove Tamok's Serve Route…") { checking = true }
        .disabled(checking)
      switch intact {
      case true?:
        Text("Run this in Terminal to remove \(route.url).").font(.caption)
        CommandRow(
          title: "Remove command",
          command: HostPairingCommands(
            helper: helper, dataDirectory: dataDirectory, tailscale: PhoneSetupCheck.tailscaleCLI()
          ).remove
        )
      case false?:
        Text("\(route.url) is no longer the route Tamok created, so Tamok shows no command for it.")
          .font(.caption)
      case nil where checked:
        Text("Could not read the Serve configuration. Open Tailscale and try again.").font(.caption)
      case nil:
        EmptyView()
      }
    }
    .task(id: checking) {
      guard checking else { return }
      intact = await PhoneSetupCheck.checkRecorded(route, dataDirectory: dataDirectory)
      checked = true
      checking = false
    }
  }
}

/// A command for the user to run in Terminal, selectable and with a Copy button.
private struct CommandRow: View {
  let title: String
  let command: String

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption.bold())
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
}
