import SwiftUI

// Small views that follow the focused tab. Each reads the tab layout or the folder it shows in its own body, so
// a tab switch runs these bodies again and not `WorkspaceView`'s, which holds the sidebar, the toolbar and the
// sheets (`WorkspaceUpdateTests`).

/// The window title, and the sidebar's keyboard focus once no tab is focused.
struct FocusedTabFollower: View {
  let workspace: Workspace
  let folderMode: Bool
  let sidebarFocused: FocusState<Bool>.Binding

  var body: some View {
    Color.clear
      .accessibilityHidden(true)
      .navigationTitle(folderMode ? workspace.windowTitle : "Tamok Workspace")
      .onChange(of: workspace.layout.focused?.id) {
        if workspace.selection == nil {
          sidebarFocused.wrappedValue = true
        }
      }
  }
}

/// A title bar button that needs a folder, such as New Worktree.
struct FolderToolbarButton: View {
  let title: String
  let systemImage: String
  let identifier: String
  let workspace: Workspace
  let enabled: (Workspace) -> Bool
  let action: () -> Void

  var body: some View {
    Button(title, systemImage: systemImage, action: action)
      .help(title)
      .disabled(!enabled(workspace))
      .accessibilityIdentifier(identifier)
  }
}

/// Top-bar Open In button for the focused tab's folder.
struct FocusedOpenInButton: View {
  let workspace: Workspace

  var body: some View {
    OpenInButton(folder: workspace.openInFolder, defaults: workspace.defaults, catalog: workspace.openIn) { folder in
      workspace.newTerminal(in: folder, script: OpenInApp.editorScript)
    }
  }
}
