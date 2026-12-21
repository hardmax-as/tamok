import SwiftUI
import TamokClient
import TamokProtocol

/// The compact tab bar directly above one split. It lists only that split's tabs, with its own
/// New Terminal (or New Tab) button and split menu.
struct SplitTabBar: View {
  let workspace: Workspace
  let split: WorkspaceLayout.Split
  let focused: Bool
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(CommandKeyMonitor.self) private var commandMonitor: CommandKeyMonitor?
  @State private var hoveringBar = false
  @State private var stripWidth: CGFloat?
  @State private var dropTargetTab: UUID?
  @State private var dropTargetEnd = false
  @State private var windowAnchor = TabBarWindowAnchorBox()

  /// The focused split keeps the plain identifiers, so ⌘T and the plus button name the same split.
  private func identifier(_ name: String) -> String {
    focused ? "reader." + name : "reader.\(name).\(split.id)"
  }

  private var newTitle: String {
    workspace.folderContext == nil ? "New Tab" : "New Terminal"
  }

  var body: some View {
    HStack(spacing: 4) {
      tabStrip
      Button(newTitle, systemImage: "plus") {
        if let folder = workspace.folderContext {
          workspace.newTerminal(in: folder, split: split.id)
        } else {
          workspace.layout.newTab(in: split.id)
        }
      }
      .help(newTitle)
      .disabled(workspace.folderContext != nil && workspace.local?.canStart != true)
      .accessibilityIdentifier(identifier("newTab"))
      AnchoredMenuButton(
        title: "Split and Window Actions",
        entries: { SplitMenuItems.anchoredEntries(workspace: workspace, split: split.id) },
        label: {
          Image(systemName: "chevron.down")
            .font(.system(size: 11, weight: .medium))
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
      )
      .fixedSize()
      .help("Split and window actions")
      .accessibilityLabel("Split and Window Actions")
      .accessibilityIdentifier(identifier("splitMenu"))
    }
    .buttonStyle(.borderless)
    .labelStyle(.iconOnly)
    .foregroundStyle(.secondary)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, 6)
    .padding(.vertical, 3)
    .background(TabBarWindowAnchor(box: windowAnchor).allowsHitTesting(false).accessibilityHidden(true))
    .onHover { hoveringBar = $0 }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(focused ? "Tabs in the focused split" : "Tabs")
    .accessibilityIdentifier("reader.tabBar.\(split.id)")
  }

  private var tabStrip: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        TabStripLayout(available: stripWidth) {
          ForEach(Array(split.tabs.enumerated()), id: \.element.id) { position, pane in
            tab(pane, number: focused && position < 9 ? position + 1 : nil)
          }
        }
        .overlay(alignment: .trailing) {
          if dropTargetEnd, dropTargetTab == nil {
            TabDropIndicator()
              .offset(x: 3)
          }
        }
        // The empty space after the tabs acts as title bar: a double-click zooms (TAM-178). Tabs keep their clicks.
        .frame(minWidth: stripWidth, alignment: .leading)
        .background { TitleBarSpace().accessibilityHidden(true) }
        .dropDestination(for: String.self) { items, _ in
          handleEndDrop(items)
        } isTargeted: { targeted in
          dropTargetEnd = targeted
        }
      }
      .scrollIndicators(.hidden)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stripWidth = $0 }
      .onChange(of: split.selected?.id, initial: true) { _, id in
        if let id {
          proxy.scrollTo(id)
        }
      }
    }
  }

  /// One tab. Internal so a test can build it and see what it reads.
  func tab(_ pane: WorkspaceLayout.Pane, number: Int?) -> some View {
    let selected = split.selected?.id == pane.id
    return SplitTabItem(
      workspace: workspace,
      pane: pane,
      selected: selected,
      focused: focused,
      number: number,
      hoveringBar: hoveringBar,
      isDropTarget: dropTargetTab == pane.id,
      reduceTransparency: reduceTransparency,
      commandMonitor: commandMonitor,
      windowAnchor: windowAnchor,
      onSelect: { focus(pane) },
      onDropTargetChanged: { targeted in
        if targeted {
          dropTargetTab = pane.id
        } else if dropTargetTab == pane.id {
          dropTargetTab = nil
        }
      },
      onDropItems: { handleTabDrop($0, onto: pane.id) },
      onDragSession: { handleTabDragSession($0, paneID: pane.id, anchor: windowAnchor) },
      onTitleDragBegan: { tabDragBegan(pane.id) },
      onTitleDragEnded: { tabDragEnded(pane.id, acceptedByOperation: $0, anchor: windowAnchor) }
    )
    .id(pane.id)
  }

  private func focus(_ pane: WorkspaceLayout.Pane) {
    if workspace.layout.focused?.id != pane.id {
      workspace.layout.focus(pane.id)
    }
  }

  private func handleTabDrop(_ items: [String], onto targetPaneID: UUID) -> Bool {
    dropTargetTab = nil
    dropTargetEnd = false
    guard let draggedID = TabDragPayload.firstID(in: items) else { return false }
    workspace.lastAcceptedTabDropID = draggedID
    return workspace.layout.moveTab(draggedID, to: targetPaneID)
  }

  private func handleEndDrop(_ items: [String]) -> Bool {
    dropTargetTab = nil
    dropTargetEnd = false
    guard let draggedID = TabDragPayload.firstID(in: items) else { return false }
    workspace.lastAcceptedTabDropID = draggedID
    return workspace.layout.moveTab(draggedID, toEndOfSplit: split.id)
  }
}

/// Isolated tab item owning its own hover state so hovering one tab never re-evaluates sibling tabs.
private struct SplitTabItem: View {
  let workspace: Workspace
  let pane: WorkspaceLayout.Pane
  let selected: Bool
  let focused: Bool
  let number: Int?
  let hoveringBar: Bool
  let isDropTarget: Bool
  let reduceTransparency: Bool
  let commandMonitor: CommandKeyMonitor?
  let windowAnchor: TabBarWindowAnchorBox
  let onSelect: () -> Void
  let onDropTargetChanged: (Bool) -> Void
  let onDropItems: ([String]) -> Bool
  let onDragSession: (DragSession) -> Void
  let onTitleDragBegan: () -> Void
  let onTitleDragEnded: (_ accepted: Bool) -> Void
  @State private var isHovered = false

  var body: some View {
    let tooltip = workspace.tabTooltip(for: pane)
    tabContent(tooltip: tooltip)
      .padding(.leading, 8)
      .padding(.trailing, 3)
      .padding(.vertical, 3)
      .background {
        TabHighlight(selected: selected, focusedSplit: focused, reduceTransparency: reduceTransparency)
      }
      .overlay(alignment: .leading) {
        if isDropTarget {
          TabDropIndicator()
        }
      }
      .contentShape(Rectangle())
      .onTapGesture(perform: onSelect)
      .onHover { isHovered = $0 }
      .draggable(TabDragPayload.encode(pane.id))
      .onDragSessionUpdated(onDragSession)
      .dropDestination(for: String.self) { items, _ in
        onDropItems(items)
      } isTargeted: { targeted in
        onDropTargetChanged(targeted)
      }
      .help(tooltip)
      .contextMenu { tabContextMenu }
      .accessibilityElement(children: .contain)
      .accessibilityHint(number.map { Text(verbatim: "Command-\($0)") } ?? Text(""))
      .accessibilityAction(named: "Move Tab Left") { _ = workspace.layout.stepTab(pane.id, by: -1) }
      .accessibilityAction(named: "Move Tab Right") { _ = workspace.layout.stepTab(pane.id, by: 1) }
  }

  @ViewBuilder
  private var tabContextMenu: some View {
    WorkspaceNotificationTabMenu(notifications: workspace.notifications, key: pane.key)
    if let shell = workspace.localShell(pane.key) {
      Button("Rename Tab…") { workspace.renamingTab = shell.id }
      if workspace.continuableConversation(for: pane) != nil {
        Button("Continue in New Terminal…") { workspace.beginContinuing(for: pane) }
      }
      Divider()
    }
    Button("Move to New Window") { workspace.moveTabToNewWindow(pane.id) }
      .disabled(!workspace.canDetach(paneID: pane.id))
    Divider()
    Button("Close Tab") { workspace.requestClose(pane.id) }
      .disabled(!workspace.layout.canCloseTab)
    let splitTabs = workspace.layout.split(containing: pane.id)?.tabs ?? []
    let tabIndex = splitTabs.firstIndex { $0.id == pane.id }
    Button("Close Other Tabs") { workspace.closeOtherTabs(keeping: pane.id) }
      .disabled(splitTabs.count < 2)
    Button("Close Tabs to the Right") { workspace.closeTabsToRight(of: pane.id) }
      .disabled(tabIndex.map { $0 >= splitTabs.count - 1 } ?? true)
  }

  private func tabContent(tooltip: String) -> some View {
    let shell = workspace.localShell(pane.key)
    let pairedState = shell == nil ? workspace.sessionState(for: pane) : nil
    let effectiveState = workspace.effectiveSessionState(for: pane)
    let title = workspace.tabTitle(for: pane)
    return HStack(spacing: 5) {
      if let shell, let signals = workspace.local?.attachment(for: shell.id)?.signals {
        LocalSignalBadge(signals: signals)
      } else {
        TabStatusMark(state: pairedState)
          .accessibilityHidden(true)
      }
      if let mark = workspace.agentMark(for: pane) {
        SidebarAgentMark(
          mark: mark,
          installed: workspace.installedMark(mark),
          size: 13,
          isWorking: effectiveState == .working,
          needsYou: effectiveState?.isNeedsYouState == true
        )
      }
      TabTitle(
        pane: pane, title: title, pairedStateLabel: pairedState.map(TabStatusMark.label(for:)),
        tooltip: tooltip, usage: { workspace.resourceSummary(for: pane.key) },
        selected: selected,
        focusToken: focused && selected && shell == nil ? pane.id : nil,
        focusedPane: { workspace.layout.focused?.id },
        onSelect: onSelect,
        onKeyFocus: {
          if workspace.layout.split(containing: pane.id)?.selected?.id == pane.id {
            onSelect()
          }
        },
        onDragBegan: onTitleDragBegan,
        onDragEnded: onTitleDragEnded
      )
      WorkspaceNotificationTabMarks(notifications: workspace.notifications, key: pane.key)
      TabCPU(workspace: workspace, key: pane.key)
      trailingSlot
    }
  }

  private var trailingSlot: some View {
    let showsClose = TabCloseVisibility.isVisible(
      tab: pane.id, selected: selected, hoveredTab: isHovered ? pane.id : nil, hoveringBar: hoveringBar
    )
    let showsHint = CommandModifierState.showsShortcutHint(
      commandHeld: commandMonitor?.isCommandHeld ?? false,
      showsClose: showsClose,
      hasNumber: number != nil
    )
    return ZStack {
      if let number {
        Text(verbatim: "⌘\(number)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
          .opacity(showsHint ? 1 : 0)
          .accessibilityHidden(true)
      }
      Button("Close Tab", systemImage: "xmark") { workspace.requestClose(pane.id) }
        .buttonStyle(TabCloseButtonStyle(visible: showsClose))
        .allowsHitTesting(showsClose)
        .help("Close Tab")
        .accessibilityIdentifier("reader.close.\(pane.id)")
        .disabled(!workspace.layout.canCloseTab)
    }
    .frame(width: 24)
  }
}

private struct TabDropIndicator: View {
  var body: some View {
    Capsule()
      .fill(WorkspaceChrome.selection)
      .frame(width: 2, height: 18)
      .accessibilityHidden(true)
  }
}

extension Workspace {
  func tabTitle(for pane: WorkspaceLayout.Pane) -> String {
    guard let key = pane.key else { return "New Tab" }
    if let shell = localShell(key) {
      return resolvedLocalTabTitle(for: shell)
    }
    return "\(sessionTitle(key)) · \(host(key.hostId)?.identity.name ?? key.hostId)"
  }

  /// The full folder path of a local tab, or the paired session's host and branch.
  func tabTooltip(for pane: WorkspaceLayout.Pane) -> String {
    guard let key = pane.key else { return "New Tab" }
    if let shell = localShell(key) {
      return local?.workingDirectory(for: shell) ?? shell.folder
    }
    let host = host(key.hostId)
    let branch = host?.store.sessions[key.sessionId]?.branch
    return [sessionTitle(key), host?.identity.name ?? key.hostId, branch].compactMap(\.self)
      .joined(separator: " · ")
  }

  private func sessionTitle(_ key: HostSessionKey) -> String {
    VTSanitizer.plainText(host(key.hostId)?.store.sessions[key.sessionId]?.title ?? key.sessionId)
  }

  /// The phone's agent mark for a local agent tab or a paired agent session.
  func agentMark(for pane: WorkspaceLayout.Pane) -> AgentIdentity.Mark? {
    guard let key = pane.key else { return nil }
    if let shell = localShell(key) {
      return shell.mark
    }
    return host(key.hostId)?.store.sessions[key.sessionId].map { AgentIdentity(session: $0).mark }
  }

  /// The state reported by the local viewer or by the paired host.
  func sessionState(for pane: WorkspaceLayout.Pane) -> SessionState? {
    guard let key = pane.key else { return nil }
    if let shell = localShell(key) {
      return local?.attachment(for: shell.id)?.signals.state
    }
    return host(key.hostId)?.store.sessions[key.sessionId]?.state
  }
}
