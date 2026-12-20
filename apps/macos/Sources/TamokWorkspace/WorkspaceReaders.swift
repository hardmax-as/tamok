import SwiftUI
import TamokClient
import TamokProtocol

private struct SessionReader: View {
  @Environment(WorkspaceAppearanceStore.self) private var appearance: WorkspaceAppearanceStore?
  let detail: WorkspaceDetail

  var body: some View {
    let fontSize = appearance?.terminalFontSize ?? WorkspaceAppearanceStore.defaultTerminalFontSize
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text("Transcript").font(.headline).accessibilityAddTraits(.isHeader)
        if detail.entries.isEmpty {
          Text(verbatim: detail.session.preview.map(PlainText.preview) ?? "No transcript available.")
            .font(.system(size: fontSize))
        }
        ForEach(detail.entries) { entry in
          VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: entry.role.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: VTSanitizer.plainText(entry.text))
              .font(.system(size: fontSize))
          }
        }
        if let screen = detail.screen {
          Divider()
          Text("Screen Preview").font(.headline).accessibilityAddTraits(.isHeader)
          ScrollView(.horizontal) {
            Text(verbatim: screen).font(.system(size: fontSize, design: .monospaced))
              .fixedSize(horizontal: true, vertical: false)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
      .padding(18)
    }
  }
}

/// The window's splits side by side or stacked, each with its own tab bar above it.
struct WorkspaceReaders: View {
  let workspace: Workspace
  var inboxMode = false
  var onAddRemoteMac: (() -> Void)?
  var onSwitchToRepositories: (() -> Void)?

  private var layout: WorkspaceLayout {
    workspace.layout
  }

  var body: some View {
    SplitContainer(
      splits: layout.isZoomed ? [layout.focusedSplit] : layout.splits,
      stacked: layout.isStacked,
      share: layout.leadingShare,
      resize: { workspace.layout.resize(leadingShare: $0) },
      content: splitColumn
    )
  }

  private func splitColumn(_ split: WorkspaceLayout.Split) -> some View {
    VStack(spacing: 0) {
      SplitTabBar(workspace: workspace, split: split, focused: split.id == layout.focusedSplit.id)
      Divider()
      if let pane = split.selected {
        reader(pane)
      } else if let local = workspace.local {
        // A folder whose last tab closed.
        LocalTerminalActions(workspace: workspace, local: local, shell: nil) { workspace.layout.focusSplit(split.id) }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(minWidth: 225)
  }

  private func reader(_ pane: WorkspaceLayout.Pane) -> some View {
    VStack(spacing: 0) {
      if let key = pane.key, let host = workspace.host(key.hostId),
         host.store.sessions[key.sessionId]?.capabilities.contains(.resize) == true
      {
        if let screen = host.store.screens[key.sessionId], let cols = screen.columns, let rows = screen.rows {
          Text("\(cols) columns × \(rows) rows").font(.caption)
        }
        if let connection = host.connection {
          PaneSizeControl(
            connection: connection,
            session: key.sessionId,
            pane: pane.id,
            epoch: host.store.sizeEpoch,
            selected: layout.focused?.id == pane.id
          )
          .id(key)
        }
      }
      paneContent(pane)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { focus(pane) })
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("reader.pane.\(pane.id)")
  }

  private func focus(_ pane: WorkspaceLayout.Pane) {
    if workspace.layout.focused?.id != pane.id {
      workspace.layout.focus(pane.id)
    }
  }

  /// One terminal view can be in one place. A detached window owns its live terminal; otherwise the focused split does.
  private func ownsLiveTerminal(_ pane: WorkspaceLayout.Pane) -> Bool {
    if let key = pane.key, workspace.isDetached(key) {
      return false
    }
    guard let focused = layout.focused, focused.id != pane.id else { return true }
    return focused.key != pane.key
  }

  @ViewBuilder
  private func paneContent(_ pane: WorkspaceLayout.Pane) -> some View {
    if let local = workspace.local, let shell = workspace.localShell(pane.key) {
      // Every visible split shows its live terminal. Only the focused split's terminal takes input.
      if let terminal = local.attachment(for: shell.id), ownsLiveTerminal(pane) {
        LocalTerminalView(
          terminal: terminal,
          contextMenuActions: TerminalContextMenuActions(
            canSplit: { workspace.canSplit },
            splitRight: { focus(pane); workspace.split(.right) },
            splitDown: { focus(pane); workspace.split(.down) }
          ),
          onFocusRequest: { focus(pane) }
        )
      } else {
        LocalTerminalActions(
          workspace: workspace, local: local, shell: shell, focus: { focus(pane) },
          close: { workspace.layout.close(pane.id) }
        )
      }
    } else if pane.key == nil, inboxMode, workspace.hosts.isEmpty {
      ContentUnavailableView {
        Label("No Paired Macs Yet", systemImage: "desktopcomputer")
      } description: {
        Text(
          "Pair another Mac to monitor remote agent sessions in Inbox, or switch to Repositories for local terminals."
        )
      } actions: {
        if let onAddRemoteMac {
          Button("Add Remote Mac…", action: onAddRemoteMac)
            .buttonStyle(.borderedProminent)
        }
        if let onSwitchToRepositories {
          Button("Open Repositories", action: onSwitchToRepositories)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityIdentifier("reader.inboxEmpty")
    } else if pane.key == nil, let local = workspace.local {
      LocalTerminalActions(workspace: workspace, local: local, shell: nil) { focus(pane) }
    } else {
      content(pane)
    }
  }

  @ViewBuilder
  private func content(_ pane: WorkspaceLayout.Pane) -> some View {
    if let detail = workspace.detail(for: pane.key) {
      if let offer = detail.session.keeperResume, let key = pane.key, let host = workspace.host(key.hostId) {
        KeeperResumeView(offer: offer, folder: detail.session.cwd ?? "", run: {
          guard workspace.host(key.hostId) === host, host.store.sessions[key.sessionId]?.keeperResume == offer,
                let connection = host.connection else { throw CancellationError() }
          let result = try await connection.resumeKeeper(session: key.sessionId, revision: offer.revision)
          if let id = result.sessionId {
            workspace.select(HostSessionKey(hostId: key.hostId, sessionId: id))
          }
        }).id(offer.revision)
      } else if let instance = detail.session.terminalInstance, let key = pane.key,
                let host = workspace.host(key.hostId)
      {
        InteractivePane(host: host, session: key.sessionId, instance: instance, pane: pane.id, selected: {
          workspace.layout.focused?.id == pane.id && workspace.selection == key &&
            workspace.host(key.hostId) === host && host.enabled && host.store.connection.isLive &&
            host.store.sessions[key.sessionId]?.terminalInstance == instance
        }, preview: { SessionReader(detail: detail) })
          .id(instance)
          .id(ObjectIdentifier(host))
      } else {
        SessionReader(detail: detail).id(pane.key)
      }
    } else if let key = pane.key {
      ContentUnavailableView(
        workspace.host(key.hostId)?.store.connection.isLive == true ? "Session unavailable" : "Disconnected",
        systemImage: "rectangle.dashed",
        description: Text(
          "\(workspace.host(key.hostId)?.identity.name ?? key.hostId) · \(key.sessionId)"
        )
      )
    } else if workspace.hosts.isEmpty {
      ContentUnavailableView("No hosts added", systemImage: "desktopcomputer", description: Text(
        "Choose Add Remote Mac to connect to a host."
      ))
    } else {
      ContentUnavailableView("Select a session", systemImage: "sidebar.left", description: Text(
        "Choose a session to read its transcript and screen preview."
      ))
    }
  }
}
