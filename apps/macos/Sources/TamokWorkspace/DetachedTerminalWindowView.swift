import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

/// Lightweight native window hosting one torn-off terminal (or paired reader) tab.
/// Reparents the exact live `LocalTerminal` view from `LocalWorkspace.attachments` with zero reconnect.
struct DetachedTerminalWindowView: View {
  static let sceneID = "detached-terminal"

  let workspace: Workspace
  let appearance: WorkspaceAppearanceStore
  var terminalPreferences = TerminalPreferencesStore()
  let paneID: UUID

  @Environment(\.dismissWindow) private var dismissWindow
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var systemColorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var confirmingClose = false

  private var solid: Bool {
    reduceTransparency || contrast == .increased
  }

  private var detached: DetachedTab? {
    workspace.detachedTabs[paneID]
  }

  var body: some View {
    let backdrop = appearance.resolvedBackdrop(for: systemColorScheme)
    let glassStyle = appearance.glassStyle
    Group {
      if let detached {
        VStack(spacing: 0) {
          header(for: detached)
          Divider()
          content(for: detached)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
          WorkspaceChrome.mainSurface(backdrop: backdrop, style: glassStyle, reduceTransparency: solid)
            .ignoresSafeArea()
        }
        .navigationTitle(windowTitle(for: detached))
        .focusedSceneValue(
          \.detachedWindowActions,
          DetachedWindowActions(
            returnToWorkspace: { returnToWorkspace() },
            closeTab: { requestClose(detached) },
            terminal: { [workspace] in
              workspace.localShell(detached.pane.key).flatMap { workspace.local?.attachment(for: $0.id) }
            }
          )
        )
        .background(
          DetachedWindowLifecycleBridge(
            workspace: workspace,
            paneID: paneID,
            shellID: workspace.localShell(detached.pane.key)?.id
          )
        )
        .alert("Close Tab?", isPresented: $confirmingClose) {
          Button("Cancel", role: .cancel) {}
            .keyboardShortcut(.defaultAction)
          Button("Close", role: .destructive) { confirmClose() }
        } message: {
          Text("This tab has work that closing would interrupt.")
        }
      } else {
        Color.clear
          .onAppear { dismissWindow(id: Self.sceneID, value: paneID) }
      }
    }
    .environment(appearance)
    .environment(terminalPreferences)
    .terminalTextSizeEqualsAlias(appearance: appearance)
    .containerBackground(
      solid ? AnyShapeStyle(WorkspaceChrome.solidWindowColor(for: backdrop)) : AnyShapeStyle(.thinMaterial),
      for: .window
    )
    .background(
      WorkspaceWindowSurface(
        reduceTransparency: solid,
        backdrop: backdrop,
        followsSystemAppearance: appearance.followsSystemAppearance
      )
    )
    .preferredColorScheme(appearance.preferredColorScheme)
    .tint(WorkspaceChrome.selection)
    .onChange(of: detached == nil) { _, missing in
      if missing {
        dismissWindow(id: Self.sceneID, value: paneID)
      }
    }
  }

  private func header(for detached: DetachedTab) -> some View {
    let pane = detached.pane
    let shell = workspace.localShell(pane.key)
    let effectiveState = workspace.effectiveSessionState(for: pane)
    return HStack(spacing: 8) {
      if let shell, let signals = workspace.local?.attachment(for: shell.id)?.signals {
        LocalSignalBadge(signals: signals)
      } else {
        TabStatusMark(state: workspace.sessionState(for: pane)).accessibilityHidden(true)
      }
      if let mark = workspace.agentMark(for: pane) {
        SidebarAgentMark(
          mark: mark,
          installed: workspace.installedMark(mark),
          size: 14,
          isWorking: effectiveState == .working,
          needsYou: effectiveState?.isNeedsYouState == true
        )
      }
      Text(verbatim: workspace.tabTitle(for: pane))
        .font(.system(size: 12.5, weight: .medium))
        .lineLimit(1)
        .truncationMode(.tail)
      if let branch = branchName(for: detached) {
        Text(verbatim: branch)
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 1.5)
          .background(Color.primary.opacity(0.07), in: Capsule())
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      headerActions(for: detached)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
  }

  @ViewBuilder
  private func headerActions(for detached: DetachedTab) -> some View {
    Button {
      returnToWorkspace()
    } label: {
      Label("Return to Workspace", systemImage: "arrow.down.right.and.arrow.up.left")
        .font(.system(size: 11.5, weight: .medium))
    }
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .help("Return tab to the main Workspace window (⇧⌘M)")
    .accessibilityIdentifier("detached.return.\(paneID)")
    Button("Close Tab", systemImage: "xmark") {
      requestClose(detached)
    }
    .buttonStyle(.borderless)
    .labelStyle(.iconOnly)
    .foregroundStyle(.secondary)
    .help("Close Tab (⌘W)")
    .accessibilityIdentifier("detached.close.\(paneID)")
  }

  @ViewBuilder
  private func content(for detached: DetachedTab) -> some View {
    let pane = detached.pane
    if let local = workspace.local, let shell = workspace.localShell(pane.key) {
      if let terminal = local.attachment(for: shell.id) {
        LocalTerminalView(terminal: terminal)
      } else {
        LocalTerminalActions(
          workspace: workspace,
          local: local,
          shell: shell,
          focus: {},
          close: { confirmClose() }
        )
      }
    } else if let detail = workspace.detail(for: pane.key) {
      DetachedSessionReader(detail: detail)
    } else {
      ContentUnavailableView(
        "Session unavailable",
        systemImage: "rectangle.dashed",
        description: Text("Return this tab to the Workspace window or close it.")
      )
    }
  }

  private func windowTitle(for detached: DetachedTab) -> String {
    let tabTitle = workspace.tabTitle(for: detached.pane)
    if let branch = branchName(for: detached), !tabTitle.contains(branch) {
      return "\(tabTitle) — \(branch)"
    }
    return tabTitle
  }

  private func branchName(for detached: DetachedTab) -> String? {
    guard let folder = detached.folder,
          let repo = workspace.local?.repository(forCheckout: folder),
          let tree = repo.worktrees?.first(where: { $0.path == folder })
    else { return nil }
    return tree.branch
  }

  private func returnToWorkspace() {
    workspace.returnDetachedTab(paneID, activateMain: true)
    dismissWindow(id: Self.sceneID, value: paneID)
  }

  private func requestClose(_ detached: DetachedTab) {
    if workspace.hasWork(detached.pane) {
      confirmingClose = true
    } else {
      confirmClose()
    }
  }

  private func confirmClose() {
    confirmingClose = false
    workspace.closeDetachedTab(paneID)
    dismissWindow(id: Self.sceneID, value: paneID)
  }
}

/// Compact read-only transcript reader for a detached paired-host session.
private struct DetachedSessionReader: View {
  @Environment(WorkspaceAppearanceStore.self) private var appearance: WorkspaceAppearanceStore?
  let detail: WorkspaceDetail

  var body: some View {
    let fontSize = appearance?.terminalFontSize ?? WorkspaceAppearanceStore.defaultTerminalFontSize
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Transcript").font(.headline)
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
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
      .padding(18)
    }
  }
}

/// Hooks a detached window's AppKit lifecycle: positions the window at the tear-off drop point,
/// gives keyboard focus to the live terminal on activation, and docks the tab back on red-button close.
private struct DetachedWindowLifecycleBridge: NSViewRepresentable {
  let workspace: Workspace
  let paneID: UUID
  let shellID: UUID?

  func makeNSView(context _: Context) -> LifecycleView {
    LifecycleView(workspace: workspace, paneID: paneID, shellID: shellID)
  }

  func updateNSView(_ view: LifecycleView, context _: Context) {
    view.workspace = workspace
    view.paneID = paneID
    view.shellID = shellID
  }

  static func dismantleNSView(_ view: LifecycleView, coordinator _: ()) {
    view.stopObserving()
  }

  final class LifecycleView: NSView {
    weak var workspace: Workspace?
    var paneID: UUID
    var shellID: UUID?
    private var positioned = false
    private var observedWindow: NSWindow?

    init(workspace: Workspace, paneID: UUID, shellID: UUID?) {
      self.workspace = workspace
      self.paneID = paneID
      self.shellID = shellID
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stopObserving()
      guard let window else { return }
      observedWindow = window
      NotificationCenter.default.addObserver(
        self, selector: #selector(windowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: window
      )
      NotificationCenter.default.addObserver(
        self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: window
      )
      if !positioned, let point = workspace?.consumeDetachedScreenPoint(for: paneID) {
        positioned = true
        let screenFrame = (NSScreen.screens.first { $0.frame.contains(point) } ?? window.screen ?? NSScreen.main)?
          .visibleFrame
        if let screenFrame {
          let frame = TabTearOffGeometry.windowFrame(
            size: window.frame.size,
            centeredUnder: point,
            visibleScreenFrame: screenFrame
          )
          window.setFrame(frame, display: true)
        }
      }
      focusDetachedTerminalIfKey()
    }

    @objc private func windowDidBecomeKey(_: Notification) {
      focusDetachedTerminalIfKey()
    }

    @objc private func windowWillClose(_: Notification) {
      workspace?.handleDetachedWindowClosed(paneID)
    }

    private func focusDetachedTerminalIfKey() {
      guard let window, window.isKeyWindow, let shellID,
            let terminal = workspace?.local?.attachment(for: shellID)
      else { return }
      terminal.takeKeyboard()
    }

    func stopObserving() {
      if let observedWindow {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: observedWindow)
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: observedWindow)
      }
      observedWindow = nil
    }
  }
}
