import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

// MARK: - Listening Ports Popover

struct ListeningPortsPopover: View {
  let ports: [WorkspaceDetectedPort]
  let openURL: (URL) -> Bool
  let copyURL: (String) -> Void
  @State private var copiedID: String?
  @State private var resetTask: Task<Void, Never>?

  init(
    ports: [WorkspaceDetectedPort],
    openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
    copyURL: @escaping (String) -> Void = { WorkspacePortForwards.copyURL($0) }
  ) {
    self.ports = ports
    self.openURL = openURL
    self.copyURL = copyURL
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Listening Ports").font(.headline)
        Spacer()
        Text(verbatim: "\(ports.count)")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      if ports.isEmpty {
        Text("No listening dev-server ports detected.")
          .font(.callout)
          .foregroundStyle(.secondary)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(ports) { entry in
              portRow(entry)
            }
          }
        }
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(14)
    .frame(width: 340)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("statusBar.ports.popover")
    .onDisappear {
      resetTask?.cancel()
      resetTask = nil
    }
  }

  private func portRow(_ entry: WorkspaceDetectedPort) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Circle().fill(.green).frame(width: 6, height: 6).accessibilityHidden(true)
        Text(verbatim: entry.displayHostPort)
          .font(.callout.monospacedDigit().weight(.medium))
        if let process = entry.port.processName {
          Text(verbatim: process).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Text(verbatim: entry.sessionTitle)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      HStack(spacing: 8) {
        if entry.isLocal {
          Button("Open in Browser") {
            if let url = ResourceText.localURL(port: entry.port.port) {
              _ = openURL(url)
            }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .accessibilityIdentifier("statusBar.ports.open.\(entry.port.port)")
        } else {
          Text("Remote host — forward port to open locally")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
        }

        Button(copiedID == entry.id ? "Copied" : (entry.isLocal ? "Copy URL" : "Copy Address")) {
          copyURL(entry.copyableAddress)
          markCopied(entry.id)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("statusBar.ports.copy.\(entry.port.port)")
      }
    }
    .padding(8)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
  }

  private func markCopied(_ id: String) {
    copiedID = id
    resetTask?.cancel()
    resetTask = Task {
      try? await Task.sleep(for: .milliseconds(1500))
      if !Task.isCancelled, copiedID == id {
        copiedID = nil
      }
    }
  }
}

// MARK: - CLI Tools & Updates Popover

struct CLIToolsPopover: View {
  let store: CLIUpdateStore
  let canRunInTerminal: Bool
  let onRefresh: () -> Void
  let onCopyCommand: (String) -> Void
  let onRunInTerminal: (CLIToolStatus) -> Void
  var onRunBatchInTerminal: ((String) -> Void)?
  @State private var copiedTool: CLIToolID?
  @State private var copiedBatch: CLIBatchAction?
  @State private var showOptionalTools = false
  @State private var resetTask: Task<Void, Never>?

  private var installedTools: [CLIToolStatus] {
    store.statuses.filter(\.isInstalled)
  }

  /// Optional agent CLIs not yet installed. Uninstalled legacy `zmx` is omitted because Tamok Rosta is built in.
  private var optionalMissingTools: [CLIToolStatus] {
    store.statuses.filter { !$0.isInstalled && $0.tool != .zmx && $0.tool != .rosta }
  }

  private var updateAllPlan: CLIBatchPlan? {
    CLIUpdateInspector.batchPlan(for: store.statuses, action: .updateInstalled)
  }

  private var installMissingPlan: CLIBatchPlan? {
    CLIUpdateInspector.batchPlan(for: store.statuses, action: .installMissing)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      if store.statuses.isEmpty {
        HStack(spacing: 8) {
          if store.isChecking {
            ProgressView().controlSize(.small)
            Text("Inspecting installed CLI versions…").font(.callout).foregroundStyle(.secondary)
          } else {
            Text("Click Refresh to check local CLI tool versions.").font(.callout).foregroundStyle(.secondary)
          }
        }
        .padding(.vertical, 8)
      } else {
        batchActionsBar
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(installedTools) { status in
              toolRow(status)
            }
            if !optionalMissingTools.isEmpty {
              DisclosureGroup("Optional Agent CLIs (\(optionalMissingTools.count))", isExpanded: $showOptionalTools) {
                VStack(alignment: .leading, spacing: 8) {
                  ForEach(optionalMissingTools) { status in
                    toolRow(status)
                  }
                }
                .padding(.top, 6)
              }
              .font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
              .padding(.top, 4)
            }
          }
        }
        .frame(maxHeight: 340)
        .fixedSize(horizontal: false, vertical: true)
      }
      Text("Update commands run only when you explicitly copy or launch them in a visible terminal.")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(14)
    .frame(width: 400)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("statusBar.cli.popover")
    .onDisappear {
      resetTask?.cancel()
      resetTask = nil
    }
  }

  private var header: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text("CLI Tools & Updates").font(.headline)
        if let checked = store.lastCheckedAt {
          Text("Checked \(WorkspaceLocale.shortenedTime(checked))")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      Button(action: onRefresh) {
        HStack(spacing: 4) {
          if store.isChecking {
            ProgressView().controlSize(.mini)
          } else {
            Image(systemName: "arrow.clockwise")
          }
          Text("Refresh")
        }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(store.isChecking)
      .accessibilityIdentifier("statusBar.cli.refresh")
    }
  }

  private func toolRow(_ status: CLIToolStatus) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Circle()
          .fill(status.isInstalled ? Color.green : Color.secondary.opacity(0.45))
          .frame(width: 6, height: 6)
          .accessibilityHidden(true)
        Text(verbatim: status.tool.displayName).font(.callout.weight(.medium))
        Spacer()
        Text(verbatim: status.displayVersion)
          .font(.caption.monospacedDigit())
          .foregroundStyle(status.isInstalled ? .primary : .secondary)
      }
      if let path = status.executablePath {
        Text(verbatim: path)
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      if status.isBundledRosta {
        Text("Bundled with Tamok Workspace · updated via Check for Updates")
          .font(.caption2)
          .foregroundStyle(.secondary)
      } else {
        HStack(spacing: 6) {
          Text(verbatim: status.updateCommand)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 4)
          toolRowActions(status)
        }
      }
    }
    .padding(8)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder
  private func toolRowActions(_ status: CLIToolStatus) -> some View {
    Button {
      onCopyCommand(status.updateCommand)
      markCopied(status.tool)
    } label: {
      Image(systemName: copiedTool == status.tool ? "checkmark" : "doc.on.doc")
        .font(.caption2)
        .frame(width: 14, height: 14)
    }
    .buttonStyle(.bordered)
    .controlSize(.mini)
    .help("Copy command")
    .accessibilityLabel("Copy \(status.tool.displayName) command")
    .accessibilityIdentifier("statusBar.cli.copy.\(status.tool.rawValue)")

    let actionTitle = status.isInstalled ? "Update" : "Install"
    Button(actionTitle) {
      onRunInTerminal(status)
    }
    .buttonStyle(.bordered)
    .controlSize(.mini)
    .disabled(!canRunInTerminal)
    .help(
      canRunInTerminal
        ? "\(actionTitle) \(status.tool.displayName) in a new visible terminal tab"
        : "Install rosta or zmx to run commands in a Workspace terminal tab"
    )
    .accessibilityIdentifier("statusBar.cli.run.\(status.tool.rawValue)")
  }

  @ViewBuilder
  private var batchActionsBar: some View {
    if updateAllPlan != nil || installMissingPlan != nil {
      HStack(spacing: 6) {
        if let updateAllPlan {
          batchButton(
            title: "Update All (\(updateAllPlan.count))",
            systemImage: "arrow.triangle.2.circlepath",
            plan: updateAllPlan,
            prominent: true,
            identifier: "statusBar.cli.updateAll"
          )
        }
        if let installMissingPlan {
          batchButton(
            title: "Install Missing (\(installMissingPlan.count))",
            systemImage: "arrow.down.circle",
            plan: installMissingPlan,
            prominent: updateAllPlan == nil,
            identifier: "statusBar.cli.installMissing"
          )
        }
        Spacer(minLength: 0)
        if let primary = updateAllPlan ?? installMissingPlan {
          Button {
            onCopyCommand(primary.command)
            markCopiedBatch(primary.action)
          } label: {
            Image(systemName: copiedBatch == primary.action ? "checkmark" : "doc.on.doc")
              .font(.caption2)
              .frame(width: 14, height: 14)
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help(primary.action == .updateInstalled ? "Copy Update All command" : "Copy Install Missing command")
          .accessibilityIdentifier("statusBar.cli.copyBatch")
        }
      }
    }
  }
}

extension CLIToolsPopover {
  @ViewBuilder
  private func batchButton(
    title: String,
    systemImage: String,
    plan: CLIBatchPlan,
    prominent: Bool,
    identifier: String
  ) -> some View {
    let label = Label(title, systemImage: systemImage)
    let action = {
      if let onRunBatchInTerminal {
        onRunBatchInTerminal(plan.command)
      } else if let first = plan.tools.first {
        onRunInTerminal(first)
      }
    }
    if prominent {
      Button(action: action) { label }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(!canRunInTerminal)
        .accessibilityIdentifier(identifier)
    } else {
      Button(action: action) { label }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!canRunInTerminal)
        .accessibilityIdentifier(identifier)
    }
  }

  private func markCopied(_ tool: CLIToolID) {
    copiedBatch = nil
    copiedTool = tool
    resetTask?.cancel()
    resetTask = Task {
      try? await Task.sleep(for: .milliseconds(1500))
      if !Task.isCancelled, copiedTool == tool {
        copiedTool = nil
      }
    }
  }

  private func markCopiedBatch(_ action: CLIBatchAction) {
    copiedTool = nil
    copiedBatch = action
    resetTask?.cancel()
    resetTask = Task {
      try? await Task.sleep(for: .milliseconds(1500))
      if !Task.isCancelled, copiedBatch == action {
        copiedBatch = nil
      }
    }
  }
}
