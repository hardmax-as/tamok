import AppKit
import SwiftUI

/// Editors and tools that can open the selected folder. Only installed apps are offered; nothing is
/// ever installed. `$EDITOR` runs in a new workspace terminal tab after the user chooses it.
/// Nonisolated, so `OpenInCatalog` can ask Launch Services for the list off the main actor.
nonisolated struct OpenInApp: Identifiable, Equatable {
  enum Kind: Equatable {
    case application(URL)
    case editorVariable
  }

  let id: String
  let name: String
  let kind: Kind

  static let lastChoiceKey = "workspace.openIn"

  struct Entry {
    let id: String
    let name: String
    let bundles: [String]

    init(_ id: String, _ name: String, _ bundles: [String]) {
      self.id = id
      self.name = name
      self.bundles = bundles
    }
  }

  /// The menu order. Several bundle identifiers cover release channels of one app.
  static let catalog: [Entry] = [
    Entry("cursor", "Cursor", ["com.todesktop.230313mzl4w4u92"]),
    Entry("zed", "Zed", ["dev.zed.Zed", "dev.zed.Zed-Preview"]),
    Entry("vscode", "VS Code", ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]),
    Entry("xcode", "Xcode", ["com.apple.dt.Xcode"]),
    Entry("android-studio", "Android Studio", ["com.google.android.studio"]),
    Entry("ghostty", "Ghostty", ["com.mitchellh.ghostty"]),
    Entry("wezterm", "WezTerm", ["com.github.wez.wezterm"]),
    Entry("kitty", "kitty", ["net.kovidgoyal.kitty"]),
    Entry("terminal", "Terminal", ["com.apple.Terminal"]),
    Entry("editor", "$EDITOR", []),
    Entry("finder", "Finder", ["com.apple.finder"]),
  ]

  /// Asks Launch Services for each app by bundle identifier. `$EDITOR` is always available
  /// because the user's login shell resolves it when the tab starts.
  static func installed(
    lookup: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
  ) -> [OpenInApp] {
    catalog.compactMap { entry in
      if entry.bundles.isEmpty {
        return OpenInApp(id: entry.id, name: entry.name, kind: .editorVariable)
      }
      guard let url = entry.bundles.lazy.compactMap(lookup).first else { return nil }
      return OpenInApp(id: entry.id, name: entry.name, kind: .application(url))
    }
  }

  /// The remembered app when it is still installed, else the first editor, else Finder.
  static func preferred(in apps: [OpenInApp], remembered: String?) -> OpenInApp? {
    apps.first { $0.id == remembered } ?? apps.first { $0.id != "editor" && $0.id != "finder" }
      ?? apps.first { $0.id == "finder" } ?? apps.first
  }

  /// The login shell resolves `$EDITOR` from the user's own configuration, as in a New Terminal tab.
  static let editorScript = #"exec "${EDITOR:-vi}" ."#

  /// Opens `folder` in this app and remembers the choice, for the title bar's button and the Worktrees menu.
  func open(_ folder: String, defaults: UserDefaults?, openEditor: (String) -> Void) {
    defaults?.set(id, forKey: Self.lastChoiceKey)
    switch kind {
    case let .application(url):
      NSWorkspace.shared.open(
        [URL(filePath: folder, directoryHint: .isDirectory)], withApplicationAt: url,
        configuration: NSWorkspace.OpenConfiguration()
      )
    case .editorVariable:
      openEditor(folder)
    }
  }

  /// Opens a single file in this app (or falls back to `$EDITOR` in its worktree).
  func openFile(_ path: String, defaults: UserDefaults?, openEditor: () -> Void) {
    defaults?.set(id, forKey: Self.lastChoiceKey)
    switch kind {
    case let .application(url):
      NSWorkspace.shared.open(
        [URL(filePath: path, directoryHint: .notDirectory)], withApplicationAt: url,
        configuration: NSWorkspace.OpenConfiguration()
      )
    case .editorVariable:
      openEditor()
    }
  }
}

struct OpenInButton: View {
  let folder: String?
  /// The workspace's preferences suite, so disposable launches never touch the user's choice.
  let defaults: UserDefaults?
  /// The installed apps and their icons, looked up off the main actor.
  let catalog: OpenInCatalog
  let openEditor: (String) -> Void

  private var apps: [OpenInApp] {
    catalog.apps
  }

  var body: some View {
    let preferred = catalog.preferred(using: defaults)
    Menu {
      ForEach(apps) { app in
        if app.id == "finder", apps.count > 1 {
          Divider()
        }
        Button {
          open(app)
        } label: {
          Label {
            Text(verbatim: app.id == preferred?.id ? "\(app.name) (Default)" : app.name)
          } icon: {
            OpenInIcon(app: app, catalog: catalog)
          }
        }
      }
      if apps.count > 1 {
        Divider()
        Menu("Set Default") {
          ForEach(apps) { app in
            Button {
              catalog.setPreferred(app.id, defaults: defaults)
            } label: {
              if app.id == preferred?.id {
                Label(app.name, systemImage: "checkmark")
              } else {
                Text(verbatim: app.name)
              }
            }
          }
        }
      }
    } label: {
      Label {
        Text(verbatim: preferred.map { "Open in \($0.name)" } ?? "Open in")
      } icon: {
        if let preferred {
          OpenInIcon(app: preferred, catalog: catalog)
        } else {
          Image(systemName: "arrow.up.forward.app")
        }
      }
    } primaryAction: {
      if let preferred {
        open(preferred)
      }
    }
    .menuStyle(.button)
    .disabled(folder == nil || apps.isEmpty)
    .help(preferred.map { "Open the selected folder in \($0.name)" } ?? "Open the selected folder")
    .accessibilityLabel(Text(verbatim: preferred.map { "Open in \($0.name)" } ?? "Open in"))
    .accessibilityIdentifier("workspace.openIn")
    .task {
      catalog.syncPreferred(from: defaults)
      catalog.load()
    }
  }

  private func open(_ app: OpenInApp) {
    guard let folder, LocalRepositories.directoryExists(folder) else { return }
    catalog.setPreferred(app.id, defaults: defaults)
    app.open(folder, defaults: defaults, openEditor: openEditor)
  }
}
