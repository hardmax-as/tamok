import SwiftUI
import TamokProtocol

/// Tracks modal sheets presented from `WorkspaceView`, sidebar modifiers, or AppKit `beginSheet` so
/// window-level tab shortcuts (`⌘W`, `⌘N`, `⌘D`, `⌘1–9`) never fire on background tabs while a sheet is open.
@Observable
final class WorkspaceModalSheetState {
  private(set) var windowSheetDepth = 0
  private(set) var explicitSheets: Set<String> = []

  var isAnySheetPresented: Bool {
    windowSheetDepth > 0 || !explicitSheets.isEmpty
  }

  func setPresented(_ identifier: String, _ presented: Bool) {
    if presented {
      explicitSheets.insert(identifier)
    } else {
      explicitSheets.remove(identifier)
    }
  }

  func beginWindowSheet() {
    windowSheetDepth += 1
  }

  func endWindowSheet() {
    windowSheetDepth = max(0, windowSheetDepth - 1)
  }

  func syncWindowSheetCount(_ count: Int) {
    windowSheetDepth = max(0, count)
  }

  func readerWorkspace(_ workspace: Workspace, blocked: Bool) -> Workspace? {
    (blocked || isAnySheetPresented) ? nil : workspace
  }
}

/// Group names, tints and collapse state for the sidebar (TAM-186). Collapse is this Mac's own preference; the
/// groups themselves live on the host.
@Observable
final class PlaceGroupEditor {
  enum Naming: Identifiable, Equatable {
    case new(moving: String?)
    case rename(UUID, current: String)

    var id: String {
      switch self {
      case let .new(place): "new " + (place ?? "")
      case let .rename(id, _): "rename " + id.uuidString
      }
    }
  }

  struct RemovablePlace: Equatable, Identifiable {
    let path: String
    let name: String

    var id: String {
      path
    }
  }

  var naming: Naming?
  var draft = ""
  var failure: PlaceGroupFailure?
  var removingPlace: RemovablePlace?
  var customizingAppearance: RepositoryAppearanceTarget?
  var repositorySettings: RepositorySettingsTarget?
  private let defaults: UserDefaults
  private(set) var collapsed: Set<UUID>
  static let collapsedKey = "workspace.collapsedGroups"

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    collapsed = Set((defaults.stringArray(forKey: Self.collapsedKey) ?? []).compactMap(UUID.init(uuidString:)))
  }

  func toggle(_ id: UUID) {
    if collapsed.remove(id) == nil {
      collapsed.insert(id)
    }
    defaults.set(collapsed.map(\.uuidString).sorted(), forKey: Self.collapsedKey)
  }

  func begin(_ naming: Naming) {
    if case let .rename(_, current) = naming {
      draft = current
    } else {
      draft = ""
    }
    self.naming = naming
  }

  /// The typed name as one line of at most `InboxGroups.maxNameCharacters`, or nil when nothing is left.
  static func name(_ text: String) -> String? {
    let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    return line.isEmpty ? nil : String(line.prefix(InboxGroups.maxNameCharacters))
  }

  /// Runs a change and keeps its failure for the alert.
  func perform(_ change: @escaping @MainActor () async throws -> Void) {
    Task { @MainActor in
      do {
        try await change()
      } catch let error as PlaceGroupFailure {
        failure = error
      } catch {
        failure = .connection(error.localizedDescription)
      }
    }
  }
}

extension InboxGroupTint {
  static let choices: [(label: String, tint: InboxGroupTint?)] = [
    ("None", nil), ("Slate", .slate), ("Stone", .stone), ("Sand", .sand),
  ]

  /// Neutral and quiet, in line with the monochrome window: a thin mark on the header, never on rows.
  var color: Color {
    switch self {
    case .slate: Color(red: 0.55, green: 0.60, blue: 0.68)
    case .stone: Color(white: 0.62)
    case .sand: Color(red: 0.72, green: 0.66, blue: 0.55)
    }
  }
}

/// A group's header: tint mark, name, the working and needs-you counts, and a collapse chevron. Its menu renames,
/// tints, moves and deletes the group, and a dropped place joins it.
struct PlaceGroupHeader: View {
  /// The orange of a session that needs you, the header's only colour besides its tint.
  static let ember = Color(red: 0.96, green: 0.58, blue: 0.26)
  let workspace: Workspace
  let group: PlaceGrouping.Group
  let editor: PlaceGroupEditor
  @Environment(\.sidebarDragAutoScroller) private var dragAutoScroller

  var body: some View {
    let collapsed = editor.collapsed.contains(group.id)
    let counts = workspace.groupCounts(group)
    Button { editor.toggle(group.id) } label: {
      HStack(spacing: 6) {
        Image(systemName: "chevron.right")
          .font(.caption2.weight(.semibold))
          .rotationEffect(.degrees(collapsed ? 0 : 90))
          .accessibilityHidden(true)
        if let tint = group.definition.tint {
          Capsule().fill(tint.color).frame(width: 3, height: 12).accessibilityHidden(true)
        }
        Text(verbatim: group.definition.name)
        Spacer(minLength: 4)
        if counts.needsYou > 0 {
          Circle().fill(PlaceGroupHeader.ember).frame(width: 6, height: 6).accessibilityHidden(true)
        }
        if let text = counts.text {
          Text(verbatim: text).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: "Group, \(group.definition.name), \(group.places.count) places"
        + (counts.text.map { ", " + $0 } ?? "") + (collapsed ? ", collapsed" : "")))
    .accessibilityIdentifier("local.placeGroup." + group.id.uuidString)
    .accessibilityAction(named: collapsed ? "Expand" : "Collapse") { editor.toggle(group.id) }
    .accessibilityAction(named: "Move Group Up") { move(-1) }
    .accessibilityAction(named: "Move Group Down") { move(1) }
    .contextMenu { menu }
    .dropDestination(for: String.self) { paths, _ in
      let places = paths.filter { workspace.sidebarPlaces.contains($0) }
      for place in places {
        editor.perform { try await workspace.moveToGroup(place, group: group.id) }
      }
      return !places.isEmpty
    } isTargeted: { targeted in
      if targeted {
        dragAutoScroller?.notifyDragActivity()
      }
    }
  }

  @ViewBuilder private var menu: some View {
    Button("Rename Group…") { editor.begin(.rename(group.id, current: group.definition.name)) }
    Menu("Tint") {
      ForEach(InboxGroupTint.choices, id: \.label) { choice in
        Toggle(choice.label, isOn: Binding(get: { group.definition.tint == choice.tint }, set: { _ in
          editor.perform { try await workspace.setGroupTint(group.id, to: choice.tint) }
        }))
      }
    }
    Divider()
    Button("Move Group Up") { move(-1) }.disabled(!workspace.canMoveGroup(group.id, by: -1))
    Button("Move Group Down") { move(1) }.disabled(!workspace.canMoveGroup(group.id, by: 1))
    Divider()
    // Only the grouping goes: its places return to This Mac, and no session or file is touched.
    Button("Delete Group") { editor.perform { try await workspace.deleteGroup(group.id) } }
  }

  private func move(_ offset: Int) {
    editor.perform { try await workspace.moveGroup(group.id, by: offset) }
  }
}

/// A place's Move to Group menu, beside its pin and order actions.
struct PlaceGroupMenu: View {
  let workspace: Workspace
  let path: String
  let editor: PlaceGroupEditor

  var body: some View {
    if workspace.groupsHost != nil {
      Divider()
      Menu("Move to Group") {
        let current = workspace.group(of: path)
        ForEach(workspace.placeGroups?.groups ?? []) { group in
          Toggle(group.name, isOn: Binding(get: { current == group.id }, set: { _ in
            editor.perform { try await workspace.moveToGroup(path, group: group.id) }
          }))
        }
        Divider()
        Button("New Group…") { editor.begin(.new(moving: path)) }
        if current != nil {
          Button("Remove from Group") { editor.perform { try await workspace.moveToGroup(path, group: nil) } }
        }
      }
    }
  }
}

/// The name prompt for a new or renamed group, and the alert for a change the host refused.
struct PlaceGroupPrompts: ViewModifier {
  @Environment(WorkspaceModalSheetState.self) private var modalSheets: WorkspaceModalSheetState?
  let workspace: Workspace
  @Bindable var editor: PlaceGroupEditor

  func body(content: Content) -> some View {
    groupAlerts(on: content)
      .alert(
        editor.removingPlace.map { "Remove “\($0.name)” from Tamok Workspace?" } ?? "",
        isPresented: Binding(
          get: { editor.removingPlace != nil },
          set: {
            if !$0 {
              editor.removingPlace = nil
            }
          }
        ),
        presenting: editor.removingPlace
      ) { place in
        Button("Cancel", role: .cancel) { editor.removingPlace = nil }
        Button("Remove from Workspace", role: .destructive) {
          editor.removingPlace = nil
          Task { await workspace.removePlace(place.path) }
        }
      } message: { place in
        Text(
          "This removes “\(place.name)” from your sidebar only. No files or Git worktrees on disk are deleted. "
            + "You can add it back anytime via Add Repository or Folder…"
        )
      }
      .sheet(item: $editor.customizingAppearance) { target in
        if let local = workspace.local {
          RepositoryAppearanceSheet(target: target, store: local.repositoryPreferences)
        }
      }
      .sheet(item: $editor.repositorySettings) { target in
        if let local = workspace.local {
          RepositorySettingsSheet(workspace: workspace, local: local, target: target)
        }
      }
      .onChange(of: editor.customizingAppearance != nil, initial: true) { _, presented in
        modalSheets?.setPresented("placeGroup.appearance", presented)
      }
      .onChange(of: editor.repositorySettings != nil, initial: true) { _, presented in
        modalSheets?.setPresented("placeGroup.repositorySettings", presented)
      }
      .onDisappear {
        modalSheets?.setPresented("placeGroup.appearance", false)
        modalSheets?.setPresented("placeGroup.repositorySettings", false)
      }
  }

  private func groupAlerts(on content: Content) -> some View {
    content
      .alert(editor.naming.map(title) ?? "", isPresented: Binding(
        get: { editor.naming != nil }, set: {
          if !$0 {
            editor.naming = nil
          }
        }
      )) {
        TextField("Name", text: $editor.draft)
        Button("Cancel", role: .cancel) { editor.naming = nil }
        Button(editor.naming.map(confirm) ?? "OK") { commit() }
          .disabled(PlaceGroupEditor.name(editor.draft) == nil)
      }
      .alert("Group Not Changed", isPresented: Binding(
        get: { editor.failure != nil }, set: {
          if !$0 {
            editor.failure = nil
          }
        }
      )) {
        Button("OK") { editor.failure = nil }
      } message: {
        Text(verbatim: editor.failure?.message ?? "")
      }
  }

  private func title(_ naming: PlaceGroupEditor.Naming) -> String {
    switch naming {
    case .new: "New Group"
    case .rename: "Rename Group"
    }
  }

  private func confirm(_ naming: PlaceGroupEditor.Naming) -> String {
    switch naming {
    case .new: "Create"
    case .rename: "Rename"
    }
  }

  private func commit() {
    guard let naming = editor.naming, let name = PlaceGroupEditor.name(editor.draft) else { return }
    editor.naming = nil
    switch naming {
    case let .new(place): editor.perform { try await workspace.createGroup(named: name, moving: place) }
    case let .rename(id, _): editor.perform { try await workspace.renameGroup(id, to: name) }
    }
  }
}
