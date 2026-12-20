import SwiftUI
import TamokClient

struct LocalSidebarLabel: View {
  enum Kind: String {
    case folder = "Folder"
    case repository = "Repository"
    case worktree = "Checkout"

    var symbol: String? {
      switch self {
      case .folder: "folder"
      case .repository: nil
      case .worktree: "arrow.triangle.branch"
      }
    }
  }

  let title: String
  let kind: Kind

  var repositoryPath: String?
  var tintColor: Color?
  var folderIconStyle: SidebarFolderIconStyle?
  @Environment(WorkspaceAppearanceStore.self) private var appearance: WorkspaceAppearanceStore?
  @State private var artwork: CGImage?

  private var resolvedFolderStyle: SidebarFolderIconStyle {
    folderIconStyle ?? appearance?.folderIconStyle ?? .aurora
  }

  var body: some View {
    if kind == .folder {
      HStack(spacing: 6) {
        SidebarFolderMark(style: resolvedFolderStyle, tintColor: tintColor, size: 15)
        Text(verbatim: title)
      }
    } else if let symbol = kind.symbol {
      Label {
        Text(verbatim: title)
      } icon: {
        if let tintColor {
          Image(systemName: symbol).foregroundStyle(tintColor).accessibilityHidden(true)
        } else {
          Image(systemName: symbol).accessibilityHidden(true)
        }
      }
    } else {
      HStack(spacing: 6) {
        if let tintColor {
          Circle().fill(tintColor).frame(width: 7, height: 7).accessibilityHidden(true)
        }
        if let artwork {
          Image(decorative: artwork, scale: 2).resizable().scaledToFit().frame(width: 16, height: 16)
        }
        // Repository names head their checkouts: small, bold and grey.
        Text(verbatim: title).font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
      }
      .task(id: repositoryPath) {
        artwork = nil
        guard let repositoryPath else { return }
        let image = await RepositoryArtwork.shared.image(at: repositoryPath)
        if !Task.isCancelled {
          artwork = image
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: kind.rawValue + ", " + title))
      .accessibilityAddTraits(.isHeader)
    }
  }
}

struct LocalSidebarButton: View {
  let title: String
  let kind: LocalSidebarLabel.Kind
  var repositoryPath: String?
  var tintColor: Color?
  var agents: [AgentIdentity.Mark] = []
  var workingAgents: Set<AgentIdentity.Mark> = []
  var needsYouAgents: Set<AgentIdentity.Mark> = []
  var installedMark: (AgentIdentity.Mark) -> CGImage? = { _ in nil }
  var fullName: String?
  /// When true, renders with a tap gesture instead of a SwiftUI `Button` so click-and-drag directly on the title
  /// starts a macOS drag session immediately while preserving full keyboard/VoiceOver press semantics.
  var prefersDragInteraction = false
  let selected: Bool
  let action: () -> Void

  private var labelContent: some View {
    HStack(alignment: .center, spacing: 5) {
      LocalSidebarLabel(title: title, kind: kind, repositoryPath: repositoryPath, tintColor: tintColor)
      if !agents.isEmpty {
        HStack(spacing: 4) {
          ForEach(agents, id: \.self) {
            SidebarAgentMark(
              mark: $0,
              installed: installedMark($0),
              isWorking: workingAgents.contains($0),
              needsYou: needsYouAgents.contains($0)
            )
          }
        }
      }
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
    .contentShape(Rectangle())
  }

  var body: some View {
    Group {
      if prefersDragInteraction {
        labelContent
          .onTapGesture(perform: action)
          .accessibilityElement(children: .combine)
          .accessibilityAddTraits(.isButton)
          .accessibilityAction(.default, action)
      } else {
        Button(action: action) {
          labelContent
        }
        .buttonStyle(.plain)
      }
    }
    // The row's rounded highlight marks the selection; the text stays primary.
    .foregroundStyle(.primary)
    .accessibilityLabel(Text(verbatim: kind.rawValue + ", " + (fullName ?? title)))
    .accessibilityValue(selected ? Text("Selected") : Text(""))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
