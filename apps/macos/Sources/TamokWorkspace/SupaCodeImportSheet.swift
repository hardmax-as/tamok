import SwiftUI

extension Workspace {
  /// Whether the Open SupaCode Sessions sheet is shown (TAM-225). Setting false closes only that sheet.
  var importingSupaCode: Bool {
    get { tabSheet == .importSupaCode }
    set {
      if newValue {
        tabSheet = .importSupaCode
      } else if tabSheet == .importSupaCode {
        tabSheet = nil
      }
    }
  }

  var canImportSupaCode: Bool {
    local?.backend != nil
  }

  /// Opens a tab for each chosen SupaCode session that is still running as listed. Each tab only attaches a viewer.
  func openSupaCodeTabs(_ chosen: [SupaCodeCandidate]) {
    guard let local else { return }
    let imported = local.importSupaCode(chosen)
    guard !imported.isEmpty else { return }
    var remembered = false
    for shell in imported where !local.listsPlace(shell.folder) {
      local.rememberFolder(shell.folder)
      remembered = true
    }
    let destination = imported.first { $0.folder == contexts.path }?.folder ?? imported[0].folder
    for shell in imported where shell.folder != destination {
      var folderLayout = contexts.folders[shell.folder] ?? .emptyFolder
      folderLayout.open(Self.key(for: shell.id))
      contexts.folders[shell.folder] = folderLayout
    }
    var destinationLayout = contexts.folders[destination] ?? .emptyFolder
    for shell in imported where shell.folder == destination {
      destinationLayout.open(Self.key(for: shell.id))
    }
    if contexts.path == destination {
      layout = destinationLayout
    } else {
      contexts.folders[destination] = destinationLayout
      chooseFolder(destination)
    }
    if remembered {
      Task { await local.refreshRepositories() }
    }
  }
}

struct SupaCodeImportSheet: ViewModifier {
  let workspace: Workspace

  private var presented: Binding<Bool> {
    Binding(get: { workspace.importingSupaCode }, set: { workspace.importingSupaCode = $0 })
  }

  func body(content: Content) -> some View {
    content.sheet(isPresented: presented) {
      SupaCodeImportView(workspace: workspace)
    }
  }
}

/// SupaCode's running sessions, grouped by repository and worktree, each opening as a Workspace tab attached to that
/// session. SupaCode's saved layout is only read.
struct SupaCodeImportView: View {
  struct Group: Identifiable {
    let path: String
    let name: String
    let candidates: [SupaCodeCandidate]
    var id: String {
      path
    }
  }

  let workspace: Workspace
  var read: @Sendable () -> [SupaCodeTab]? = SupaCodeLayout.read
  @Environment(\.dismiss) private var dismiss
  @State private var candidates: [SupaCodeCandidate]?
  @State private var unreadable = false
  @State private var chosen: Set<UUID> = []

  @concurrent static func load(_ read: @Sendable () -> [SupaCodeTab]?) async -> [SupaCodeTab]? {
    read()
  }

  /// Groups by repository folder, so two repositories with the same name stay apart.
  static func groups(_ candidates: [SupaCodeCandidate]) -> [Group] {
    Dictionary(grouping: candidates, by: \.tab.groupPath)
      .map { Group(path: $0.key, name: $0.value[0].tab.group, candidates: $0.value) }
      .sorted { ($0.name, $0.path) < ($1.name, $1.path) }
  }

  /// The worktree and, when the tab works in a subfolder, that folder.
  static func detail(_ tab: SupaCodeTab) -> String {
    let worktree = SupaCodeTab.plain(URL(filePath: tab.worktree, directoryHint: .isDirectory).lastPathComponent)
    guard tab.folder != tab.worktree else { return worktree }
    return worktree + " · " + SupaCodeTab
      .plain(URL(filePath: tab.folder, directoryHint: .isDirectory).lastPathComponent)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Open SupaCode Sessions").font(.title2.bold())
      Text(
        "Each tab attaches to its running SupaCode session. Nothing is restarted or stopped, SupaCode keeps its "
          + "tabs, and both apps can stay attached."
      )
      .fixedSize(horizontal: false, vertical: true)
      list
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(chosen.count == 1 ? "Open 1 Tab" : "Open \(chosen.count) Tabs") {
          workspace.openSupaCodeTabs((candidates ?? []).filter { chosen.contains($0.id) })
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(chosen.isEmpty)
      }
    }
    .padding(20)
    .frame(width: 520)
    .task {
      // Up to 4 MiB of SupaCode's preferences, decoded off the main actor.
      guard let tabs = await Self.load(read) else {
        unreadable = true
        return
      }
      let found = workspace.local?.supaCodeCandidates(tabs: tabs) ?? []
      candidates = found
      chosen = Set(found.map(\.id))
    }
  }

  @ViewBuilder private var list: some View {
    if unreadable {
      Text("SupaCode\u{2019}s saved tabs could not be read.").foregroundStyle(.secondary)
    } else if let candidates, candidates.isEmpty {
      Text("No running SupaCode sessions to open. Sessions already open here are not listed.")
        .foregroundStyle(.secondary)
    } else if let candidates {
      List {
        ForEach(Self.groups(candidates)) { group in
          Section(group.name) {
            ForEach(group.candidates) { candidate in
              Toggle(isOn: selection(candidate.id)) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(verbatim: candidate.tab.title)
                  Text(verbatim: Self.detail(candidate.tab)).font(.caption).foregroundStyle(.secondary)
                }
              }
            }
          }
        }
      }
      .frame(minHeight: 260)
      .accessibilityIdentifier("supacode.import.list")
    } else {
      ProgressView().frame(maxWidth: .infinity)
    }
  }

  private func selection(_ id: UUID) -> Binding<Bool> {
    Binding(get: { chosen.contains(id) }, set: { on in
      if on {
        chosen.insert(id)
      } else {
        chosen.remove(id)
      }
    })
  }
}
