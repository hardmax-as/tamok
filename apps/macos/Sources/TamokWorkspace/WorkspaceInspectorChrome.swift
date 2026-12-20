import SwiftUI

extension WorkspaceChrome {
  /// Lightweight tonal tint for the right-side inspector pane over the detail container's single
  /// Liquid Glass layer (never double-stacked and strictly confined below the unified topbar).
  @ViewBuilder
  static func inspectorSurface(
    backdrop: WorkspaceBackdrop,
    style: WorkspaceGlassStyle,
    reduceTransparency: Bool
  ) -> some View {
    if reduceTransparency {
      solidSidebarColor(for: backdrop)
    } else {
      switch style {
      case .monolithGlass:
        Color.clear
      case .subtleStep:
        switch backdrop {
        case .tamokdalen:
          Color(red: 0.02, green: 0.05, blue: 0.08).opacity(0.24)
        case .dark:
          Color.black.opacity(0.18)
        case .light:
          Color(red: 0.85, green: 0.89, blue: 0.94).opacity(0.30)
        }
      case .auroraVeil, .auroraCrown, .reededAuroraGlass:
        let texture = WorkspaceGlassTextureCache.shared.image(for: backdrop, style: style, region: .inspector)
        Image(nsImage: texture)
          .resizable()
          .interpolation(.high)
          .opacity(0.45)
          .allowsHitTesting(false)
      }
    }
  }
}

/// Crisp 1 pt horizontal hairline separating the unified topbar from the detail and inspector panes below
/// whenever an inspector panel is open. Reads `inspector.isPresented` in its own body so toggling the
/// inspector never invalidates `WorkspaceView.body`.
struct WorkspaceDetailTopHairline: View {
  let inspector: WorkspaceInspector

  var body: some View {
    if inspector.isPresented {
      Rectangle()
        .fill(Color(nsColor: .separatorColor).opacity(0.65))
        .frame(height: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

/// Native toolbar control toggling between Files (`⌘⌥F`), Changes (`⌘⌥C`), and Pull Request (`⌘⌥P`) inspectors.
/// Leaves outer glass chrome to macOS's toolbar capsule so no double-capsule artifact appears.
struct WorkspaceInspectorToolbar: View {
  let inspector: WorkspaceInspector
  @State private var hovered: WorkspaceInspectorPanel?

  var body: some View {
    HStack(spacing: 3) {
      panelButton(.files, shortcut: "⌘⌥F")
      panelButton(.changes, shortcut: "⌘⌥C")
      panelButton(.pullRequest, shortcut: "⌘⌥P")
    }
    .padding(.horizontal, 6)
    .frame(height: 28)
    .fixedSize()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.inspector.toolbar")
  }

  private func panelButton(_ panel: WorkspaceInspectorPanel, shortcut: String) -> some View {
    let active = inspector.panel == panel
    let isHovered = hovered == panel
    return Button {
      inspector.toggle(panel)
    } label: {
      Image(systemName: panel.systemImage)
        .font(.callout)
        .foregroundStyle(active ? WorkspaceChrome.selection : (isHovered ? .primary : .secondary))
        .frame(width: 28, height: 24)
        .background(
          active
            ? WorkspaceChrome.selection.opacity(0.20)
            : (isHovered ? Color.primary.opacity(0.12) : Color.clear),
          in: Capsule()
        )
        .contentShape(Capsule())
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      if hovering {
        hovered = panel
      } else if hovered == panel {
        hovered = nil
      }
    }
    .help("\(active ? "Hide" : "Show") \(panel.title) Inspector (\(shortcut))")
    .accessibilityLabel("\(panel.title) Inspector")
    .accessibilityValue(active ? "Shown" : "Hidden")
    .accessibilityIdentifier("workspace.inspector.toggle.\(panel.rawValue)")
  }
}
