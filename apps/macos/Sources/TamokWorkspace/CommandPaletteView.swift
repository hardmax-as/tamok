import SwiftUI

/// Keyboard-first Command Palette & Quick Switcher (`⌘P` / `⇧⌘P`) for tabs, worktrees, and workspace actions.
struct CommandPaletteView: View {
  let items: [CommandPaletteItem]
  var dynamicItems: ((String) -> [CommandPaletteItem])?
  var recency: CommandPaletteRecency = .shared
  let dismiss: () -> Void

  @State private var query = ""
  @State private var selectedID: String?
  @FocusState private var fieldFocused: Bool

  private var filtered: [CommandPaletteItem] {
    let extras = dynamicItems?(query) ?? []
    let combined = extras + items
    return CommandPaletteMatcher.filter(combined, query: query, recencyRanks: recency.rankMap())
  }

  private var selectedIndex: Int {
    guard let selectedID, let index = filtered.firstIndex(where: { $0.id == selectedID }) else {
      return 0
    }
    return index
  }

  var body: some View {
    VStack(spacing: 0) {
      searchHeader
      Divider()
      resultsList
      Divider()
      footerHints
    }
    .frame(width: 560, height: 420)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.commandPalette")
    .onAppear {
      selectedID = filtered.first?.id
      fieldFocused = true
    }
    .onChange(of: query) { _, _ in
      selectedID = filtered.first?.id
    }
    .onKeyPress(.upArrow) {
      moveSelection(by: -1)
      return .handled
    }
    .onKeyPress(.downArrow) {
      moveSelection(by: 1)
      return .handled
    }
    .onKeyPress(.escape) {
      dismiss()
      return .handled
    }
  }

  private var searchHeader: some View {
    HStack(spacing: 10) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
      TextField("Jump to tab, folder, file:line, #PR, or command…", text: $query)
        .textFieldStyle(.plain)
        .font(.system(size: 15))
        .focused($fieldFocused)
        .onSubmit { executeSelected() }
        .accessibilityIdentifier("workspace.commandPalette.field")
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Clear search")
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  private var resultsList: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) {
          if filtered.isEmpty {
            ContentUnavailableView(
              "No matching commands",
              systemImage: "magnifyingglass",
              description: Text("Try a tab title, folder name, or action like \"Clear\" or \"Font\".")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
          } else {
            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
              row(item, selected: index == selectedIndex)
                .id(item.id)
                .onTapGesture { run(item) }
            }
          }
        }
        .padding(8)
      }
      .onChange(of: selectedID) { _, id in
        if let id {
          proxy.scrollTo(id)
        }
      }
    }
  }

  private func row(_ item: CommandPaletteItem, selected: Bool) -> some View {
    HStack(spacing: 10) {
      Image(systemName: item.systemImage)
        .font(.system(size: 13))
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .frame(width: 20)
      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: item.title)
          .font(.callout.weight(.medium))
          .lineLimit(1)
        Text(verbatim: item.subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer(minLength: 8)
      Text(verbatim: item.kind.rawValue)
        .font(.caption2.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.06), in: Capsule())
      if let shortcut = item.shortcut {
        Text(verbatim: shortcut)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(
      selected ? WorkspaceChrome.selection.opacity(0.22) : Color.clear,
      in: RoundedRectangle(cornerRadius: 7, style: .continuous)
    )
    .contentShape(Rectangle())
    .accessibilityIdentifier("workspace.commandPalette.item.\(item.id)")
  }

  private var footerHints: some View {
    HStack(spacing: 14) {
      Label("↑↓ Navigate", systemImage: "arrow.up.arrow.down")
      Label("↩ Run", systemImage: "return")
      Label("Esc Close", systemImage: "escape")
      Spacer()
      Text(verbatim: "\(filtered.count) results")
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
  }

  private func moveSelection(by delta: Int) {
    guard !filtered.isEmpty else { return }
    let next = (selectedIndex + delta + filtered.count) % filtered.count
    selectedID = filtered[next].id
  }

  private func executeSelected() {
    guard filtered.indices.contains(selectedIndex) else { return }
    run(filtered[selectedIndex])
  }

  private func run(_ item: CommandPaletteItem) {
    recency.record(item.id)
    dismiss()
    item.perform()
  }
}
