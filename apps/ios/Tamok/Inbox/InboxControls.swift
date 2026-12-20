import SwiftUI
import TamokClient

/// The inbox views and sort menu, with bulk controls for the current view's groups, and the Active filter below.
struct InboxControls: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Binding var mode: InboxMode
  @Binding var sort: InboxSort
  var showsHostsMode = true
  var showRowResources: Binding<Bool>?
  let collapseAll: () -> Void
  let expandAll: () -> Void
  var manageGroups: (() -> Void)?
  /// The Active filter's stored choice and live count; nil hides the filter.
  var activeFilter: (isOn: Binding<Bool>, count: Int)?

  private var visibleModes: [InboxMode] {
    showsHostsMode ? InboxMode.allCases : InboxMode.allCases.filter { $0 != .machine }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      groupingAndSort
      if let activeFilter {
        InboxActiveFilterBar(isOn: activeFilter.isOn, activeCount: activeFilter.count)
      }
    }
  }

  private var groupingAndSort: some View {
    HStack(spacing: 4) {
      if typeSize > .large {
        groupingMenu
        Spacer(minLength: 0)
      } else {
        segments
      }
      Menu {
        Picker("Sort", selection: $sort) {
          ForEach(InboxSort.allCases, id: \.self) { sort in
            Text(sort.label).tag(sort)
          }
        }
        if let manageGroups {
          Button("Manage groups…", systemImage: "folder", action: manageGroups)
            .accessibilityIdentifier("folder-groups-manage")
        }
        if let showRowResources {
          Toggle("Show CPU & RAM on cards", systemImage: "cpu", isOn: showRowResources)
            .accessibilityIdentifier("inbox-toggle-row-resources")
        }
        Section {
          Button("Collapse all", systemImage: "chevron.up", action: collapseAll)
            .accessibilityIdentifier("inbox-collapse-all")
          Button("Expand all", systemImage: "chevron.down", action: expandAll)
            .accessibilityIdentifier("inbox-expand-all")
        }
      } label: {
        Image(systemName: "arrow.up.arrow.down")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(isDefault ? Palette.inkSecondary : Color.black)
          .frame(width: 34, height: 32)
          .toggleCapsule(isOn: !isDefault)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .accessibilityLabel("Sort")
      .accessibilityValue(sort.label)
      .accessibilityIdentifier("inbox-sort-menu")
    }
  }

  private var groupingMenu: some View {
    Menu {
      Picker("Group sessions", selection: $mode) {
        ForEach(visibleModes, id: \.self) { group in
          Text(group.label).tag(group)
        }
      }
    } label: {
      HStack {
        Text(mode.label)
        Image(systemName: "chevron.down").imageScale(.small)
      }
      .font(.hanken(.subheadline, weight: .semibold))
      .foregroundStyle(Palette.ink)
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .controlGlass(interactive: true)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Group sessions")
    .accessibilityValue(mode.label)
    .accessibilityIdentifier("inbox-mode-picker")
  }

  private var segments: some View {
    HStack(spacing: 0) {
      ForEach(visibleModes, id: \.self) { group in
        Button {
          mode = group
        } label: {
          Text(group.label)
            .font(.hanken(.footnote, weight: group == mode ? .semibold : .medium))
            .fixedSize()
            .foregroundStyle(group == mode ? Color.black : Palette.ink)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background {
              if group == mode {
                SelectedCapsule()
              }
            }
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .accessibilityAddTraits(group == mode ? .isSelected : [])
      }
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 3)
    .controlGlass()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("inbox-mode-picker")
  }

  private var isDefault: Bool {
    sort == .defaultOrder
  }
}

extension View {
  /// A glass capsule that turns into the white selected capsule when on, like the selected view segment. Shared by
  /// the sort menu (tinted when not the default order) and the Active filter.
  func toggleCapsule(isOn: Bool) -> some View {
    background {
      if isOn {
        SelectedCapsule()
      }
    }
    .controlGlass(interactive: true)
    .overlay {
      if !isOn {
        Capsule().strokeBorder(Palette.controlBorder).allowsHitTesting(false)
      }
    }
  }
}

extension EnvironmentValues {
  @Entry var inboxSearchFocusRequest: UUID?
}

struct InboxSearchField: View {
  @Environment(\.inboxSearchFocusRequest) private var focusRequest
  @Environment(InboxHeaderScroll.self) private var headerScroll: InboxHeaderScroll?
  @AccessibilityFocusState(for: .voiceOver) private var accessibilityFocused: Bool
  @Binding var query: String
  var focused: FocusState<Bool>.Binding

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.subheadline)
        .foregroundStyle(Palette.inkSecondary)
        .accessibilityHidden(true)
      TextField(
        "Title, repository or path", text: $query,
        prompt: Text("Title, repository or path").foregroundStyle(Palette.inputPrompt)
      )
      .font(.hanken(.subheadline))
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .submitLabel(.search)
      .focused(focused)
      .onSubmit { focused.wrappedValue = false }
      .accessibilityLabel("Search sessions")
      .accessibilityIdentifier("inbox-search")
      .accessibilityFocused($accessibilityFocused)
      .onChange(of: focusRequest) { _, request in
        if request != nil {
          accessibilityFocused = true
        }
      }
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.subheadline)
            .frame(minWidth: 36, minHeight: 36)
            .contentShape(.rect)
        }
        .foregroundStyle(Palette.inkSecondary)
        .accessibilityLabel("Clear search")
        .accessibilityIdentifier("inbox-search-clear")
      }
    }
    .padding(.leading, 12)
    .padding(.trailing, query.isEmpty ? 12 : 0)
    .frame(minHeight: 36)
    .controlGlass()
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("inbox-content")) } action: { frame in
      headerScroll?.measuredSearch(top: frame.minY, bottom: frame.maxY)
    }
  }
}

struct InboxSearchHistoryButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label("Search past sessions", systemImage: "clock.arrow.circlepath")
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
    }
    .accessibilityIdentifier("inbox-search-history")
  }
}
