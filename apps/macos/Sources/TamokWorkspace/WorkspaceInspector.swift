import AppKit
import Observation
import SwiftUI
import TamokProtocol

/// Panels hosted in the collapsible right-side inspector of Tamok Workspace (TAM-240).
nonisolated enum WorkspaceInspectorPanel: String, CaseIterable, Equatable, Sendable {
  case files
  case changes
  case pullRequest

  var title: String {
    switch self {
    case .files: "Files"
    case .changes: "Changes"
    case .pullRequest: "Pull Request"
    }
  }

  var systemImage: String {
    switch self {
    case .files: "folder"
    case .changes: "plus.forwardslash.minus"
    case .pullRequest: "arrow.triangle.pull"
    }
  }

  var defaultWidth: CGFloat {
    WorkspaceInspector.defaultWidth
  }

  var minWidth: CGFloat {
    WorkspaceInspector.minWidth
  }

  var maxWidth: CGFloat {
    WorkspaceInspector.maxWidth
  }

  var panelWidth: CGFloat {
    defaultWidth
  }
}

/// Active local worktree context followed by the right-side inspector panels.
nonisolated struct SelectedWorktreeContext: Equatable, Sendable {
  let folder: String
  let repository: String?
  let branch: String?
}

/// Observable state for the collapsible right-side inspector, kept separate from `WorkspaceView`'s body
/// so toggling or switching panels never invalidates the window chrome or disturbs terminal focus.
@Observable
final class WorkspaceInspector {
  nonisolated static let sharedWidthKey = "workspace.inspector.width"
  nonisolated static let defaultWidth: CGFloat = 400
  nonisolated static let minWidth: CGFloat = 260
  nonisolated static let maxWidth: CGFloat = 960
  nonisolated static let minReaderWidth: CGFloat = 260

  private(set) var panel: WorkspaceInspectorPanel?
  private(set) var availableDetailWidth: CGFloat?
  private var preferredWidth: CGFloat?
  private let defaults: UserDefaults?
  let pullRequestDetails: PullRequestDetailStore
  let fileTree: WorktreeFileTree
  let diffStore: WorktreeDiffStore
  let gitActions: WorktreeGitActionStore

  init(
    panel: WorkspaceInspectorPanel? = nil,
    defaults: UserDefaults? = nil,
    pullRequestDetails: PullRequestDetailStore = PullRequestDetailStore(),
    fileTree: WorktreeFileTree = WorktreeFileTree(),
    diffStore: WorktreeDiffStore = WorktreeDiffStore(),
    gitActions: WorktreeGitActionStore = WorktreeGitActionStore()
  ) {
    self.panel = panel
    self.defaults = defaults
    self.pullRequestDetails = pullRequestDetails
    self.fileTree = fileTree
    self.diffStore = diffStore
    self.gitActions = gitActions
    preferredWidth = Self.loadInitialWidth(from: defaults)
  }

  private static func loadInitialWidth(from defaults: UserDefaults?) -> CGFloat? {
    guard let defaults else { return nil }
    let shared = defaults.double(forKey: sharedWidthKey)
    if shared > 0 {
      return min(max(CGFloat(shared).rounded(), minWidth), maxWidth)
    }
    // Seamlessly migrate legacy per-panel widths to the single shared inspector width.
    for legacyPanel in [WorkspaceInspectorPanel.changes, .pullRequest, .files] {
      let legacy = defaults.double(forKey: widthKey(for: legacyPanel))
      if legacy > 0 {
        return min(max(CGFloat(legacy).rounded(), minWidth), maxWidth)
      }
    }
    return nil
  }

  static func widthKey(for panel: WorkspaceInspectorPanel) -> String {
    "workspace.inspector.width.\(panel.rawValue)"
  }

  var isPresented: Bool {
    panel != nil
  }

  func toggle(_ target: WorkspaceInspectorPanel) {
    panel = panel == target ? nil : target
  }

  func show(_ target: WorkspaceInspectorPanel) {
    panel = target
  }

  func hide() {
    panel = nil
  }

  /// Opens the Changes inspector in Working Tree scope focused on a specific relative file path.
  func openDiff(for relativePath: String) {
    diffStore.requestSelection(relativePath)
    show(.changes)
  }

  func updateAvailableDetailWidth(_ width: CGFloat) {
    guard width > 0 else { return }
    if let current = availableDetailWidth, abs(current - width) < 1 {
      return
    }
    availableDetailWidth = width
  }

  func clampedWidth(_ candidate: CGFloat) -> CGFloat {
    let dynamicMax: CGFloat = if let available = availableDetailWidth, available > 0 {
      min(Self.maxWidth, max(Self.minWidth, available - Self.minReaderWidth))
    } else {
      Self.maxWidth
    }
    return min(max(candidate.rounded(), Self.minWidth), dynamicMax)
  }

  func clampedWidth(_ candidate: CGFloat, for _: WorkspaceInspectorPanel) -> CGFloat {
    clampedWidth(candidate)
  }

  var currentWidth: CGFloat {
    clampedWidth(preferredWidth ?? Self.defaultWidth)
  }

  func width(for _: WorkspaceInspectorPanel) -> CGFloat {
    currentWidth
  }

  func setWidth(_ candidate: CGFloat) {
    let clamped = clampedWidth(candidate)
    preferredWidth = clamped
    defaults?.set(Double(clamped), forKey: Self.sharedWidthKey)
  }

  func setWidth(_ candidate: CGFloat, for _: WorkspaceInspectorPanel) {
    setWidth(candidate)
  }

  func resetWidth() {
    preferredWidth = nil
    defaults?.removeObject(forKey: Self.sharedWidthKey)
    for item in WorkspaceInspectorPanel.allCases {
      defaults?.removeObject(forKey: Self.widthKey(for: item))
    }
  }

  func resetWidth(for _: WorkspaceInspectorPanel) {
    resetWidth()
  }
}

extension Workspace {
  /// The currently focused local worktree path, its owning repository root, and its branch (when Git).
  var selectedWorktreeContext: SelectedWorktreeContext? {
    guard let folder = existingFolder else { return nil }
    guard let repo = local?.repository(forCheckout: folder) else {
      return SelectedWorktreeContext(folder: folder, repository: nil, branch: nil)
    }
    let branch = repo.worktrees?.first { $0.path == folder }?.branch
    return SelectedWorktreeContext(folder: folder, repository: repo.id, branch: branch)
  }
}

/// Renders the right-side inspector beside `WorkspaceReaders` without remounting terminal views.
struct WorkspaceInspectorHost: View {
  let workspace: Workspace
  let solid: Bool
  var backdrop: WorkspaceBackdrop = .tamokdalen
  var style: WorkspaceGlassStyle = .subtleStep
  @State private var dragWidth: CGFloat?

  var body: some View {
    if let panel = workspace.inspector.panel {
      let currentWidth = workspace.inspector.clampedWidth(
        dragWidth ?? workspace.inspector.width(for: panel),
        for: panel
      )
      WorkspaceInspectorResizeDivider(
        panel: panel,
        width: currentWidth,
        onDragChanged: { proposed in
          dragWidth = workspace.inspector.clampedWidth(proposed, for: panel)
        },
        onDragEnded: { finalWidth in
          workspace.inspector.setWidth(finalWidth, for: panel)
          dragWidth = nil
        },
        onReset: {
          dragWidth = nil
          workspace.inspector.resetWidth(for: panel)
        }
      )
      Group {
        switch panel {
        case .files:
          FilesInspectorView(workspace: workspace) { workspace.inspector.hide() }
        case .changes:
          DiffInspectorView(workspace: workspace) { workspace.inspector.hide() }
        case .pullRequest:
          PullRequestInspectorView(workspace: workspace) { workspace.inspector.hide() }
        }
      }
      .frame(width: currentWidth)
      .frame(maxHeight: .infinity)
      .background {
        WorkspaceChrome.inspectorSurface(backdrop: backdrop, style: style, reduceTransparency: solid)
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("workspace.inspector.\(panel.rawValue)")
      .onChange(of: panel) { _, _ in
        dragWidth = nil
      }
    }
  }
}

/// Draggable vertical separator along the leading edge of the right-side inspector.
private struct WorkspaceInspectorResizeDivider: View {
  static let thickness: CGFloat = 1
  static let hitWidth: CGFloat = 8
  static let keyboardStep: CGFloat = 24

  let panel: WorkspaceInspectorPanel
  let width: CGFloat
  let onDragChanged: (CGFloat) -> Void
  let onDragEnded: (CGFloat) -> Void
  let onReset: () -> Void

  @State private var dragStartWidth: CGFloat?
  @State private var hovered = false
  @State private var cursorPushed = false

  private var isDragging: Bool {
    dragStartWidth != nil
  }

  var body: some View {
    Color.clear
      .frame(width: Self.thickness)
      .overlay {
        Rectangle()
          .fill(hovered || isDragging ? WorkspaceChrome.selection.opacity(0.75) : Color(nsColor: .separatorColor))
          .frame(width: hovered || isDragging ? 2 : Self.thickness)
          .allowsHitTesting(false)
      }
      .overlay {
        Color.clear
          .frame(width: Self.hitWidth)
          .contentShape(Rectangle())
          .onHover { inside in
            hovered = inside
            syncCursor()
          }
          .onDisappear {
            hovered = false
            dragStartWidth = nil
            popCursorIfNeeded()
          }
          .onTapGesture(count: 2) {
            onReset()
          }
          .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
              .onChanged { value in
                let start = dragStartWidth ?? width
                if dragStartWidth == nil {
                  dragStartWidth = start
                  syncCursor()
                }
                // Leading edge of a right-anchored panel: dragging left increases width.
                onDragChanged(start - value.translation.width)
              }
              .onEnded { value in
                let start = dragStartWidth ?? width
                dragStartWidth = nil
                onDragEnded(start - value.translation.width)
                syncCursor()
              }
          )
      }
      .animation(.easeOut(duration: 0.12), value: hovered)
      .help("Drag to resize \(panel.title) Inspector · Double-click to reset width")
      .accessibilityElement()
      .accessibilityLabel("\(panel.title) Inspector divider")
      .accessibilityValue(Text(verbatim: "\(Int(width.rounded())) points"))
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: onDragEnded(width + Self.keyboardStep)
        case .decrement: onDragEnded(width - Self.keyboardStep)
        @unknown default: break
        }
      }
      .accessibilityIdentifier("workspace.inspector.divider")
  }

  private func syncCursor() {
    let wantsResize = hovered || isDragging
    if wantsResize, !cursorPushed {
      cursorPushed = true
      NSCursor.resizeLeftRight.push()
    } else if !wantsResize {
      popCursorIfNeeded()
    }
  }

  private func popCursorIfNeeded() {
    guard cursorPushed else { return }
    cursorPushed = false
    NSCursor.pop()
  }
}
