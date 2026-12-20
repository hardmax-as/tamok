import AppKit
import SwiftUI
import TamokClient

/// Minimalist capsule search input matching `SidebarFilterBar`'s Liquid Glass material and compact proportions.
struct SidebarSearchBar: View {
  @Binding var text: String
  var focused: FocusState<Bool>.Binding
  var onFocusChange: ((Bool) -> Void)?
  var onDismiss: (() -> Void)?

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  private var solid: Bool {
    reduceTransparency || contrast == .increased
  }

  private var active: Bool {
    focused.wrappedValue || !text.isEmpty
  }

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(active ? .primary : .secondary)
        .accessibilityHidden(true)

      SidebarSearchTextField(
        placeholder: "Search repos, tabs, sessions…",
        text: $text,
        isFocused: focused.wrappedValue,
        onFocusChange: { isFocused in
          if focused.wrappedValue != isFocused {
            focused.wrappedValue = isFocused
          }
          onFocusChange?(isFocused)
        },
        onEscape: {
          if !text.isEmpty {
            text = ""
          }
          focused.wrappedValue = false
          onDismiss?()
        }
      )
      .frame(maxWidth: .infinity)
      .frame(height: 16)
      .focusEffectDisabled()
      .accessibilityLabel("Search sidebar")
      .accessibilityIdentifier("sidebar.search.field")

      if !text.isEmpty || onDismiss != nil {
        Button {
          if !text.isEmpty {
            text = ""
          } else {
            focused.wrappedValue = false
            onDismiss?()
          }
        } label: {
          Image(systemName: !text.isEmpty ? "xmark.circle.fill" : "xmark")
            .font(.system(size: !text.isEmpty ? 11 : 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 14, height: 14)
        }
        .buttonStyle(.plain)
        .help(!text.isEmpty ? "Clear search" : "Hide search (Esc)")
        .accessibilityLabel(!text.isEmpty ? "Clear search" : "Hide search")
        .accessibilityIdentifier("sidebar.search.clear")
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(pillFill)
    .overlay(Capsule().stroke(pillStroke, lineWidth: 0.75))
    .padding(.horizontal, 10)
    .padding(.top, 4)
    .padding(.bottom, 2)
    .onChange(of: focused.wrappedValue) { _, isFocused in
      onFocusChange?(isFocused)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar.search.bar")
  }

  @ViewBuilder
  private var pillFill: some View {
    if active {
      Capsule().fill(
        colorScheme == .light
          ? Color.black.opacity(solid ? 0.08 : 0.05)
          : Color.white.opacity(solid ? 0.14 : 0.09)
      )
    } else if solid {
      Capsule().fill(Color.primary.opacity(0.08))
    } else {
      Capsule().fill(.ultraThinMaterial)
    }
  }

  private var pillStroke: Color {
    if active {
      return WorkspaceChrome.selection.opacity(solid ? 0.65 : 0.45)
    }
    return Color.primary.opacity(solid ? 0.20 : 0.10)
  }
}

/// Borderless, transparent AppKit text field so the sidebar search capsule never shows an opaque gray focus box.
private struct SidebarSearchTextField: NSViewRepresentable {
  let placeholder: String
  @Binding var text: String
  let isFocused: Bool
  let onFocusChange: (Bool) -> Void
  let onEscape: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField(string: text)
    field.placeholderString = placeholder
    field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.backgroundColor = .clear
    field.focusRingType = .none
    field.lineBreakMode = .byTruncatingTail
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text {
      field.stringValue = text
    }
    guard let window = field.window else { return }
    let currentlyFocused = window.firstResponder === field.currentEditor()
    if isFocused, !currentlyFocused {
      window.makeFirstResponder(field)
      if let editor = field.currentEditor() as? NSTextView {
        editor.drawsBackground = false
        editor.backgroundColor = .clear
      }
    } else if !isFocused, currentlyFocused {
      window.makeFirstResponder(nil)
    }
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: SidebarSearchTextField

    init(parent: SidebarSearchTextField) {
      self.parent = parent
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
      if let editor = (notification.object as? NSTextField)?.currentEditor() as? NSTextView {
        editor.drawsBackground = false
        editor.backgroundColor = .clear
      }
      parent.onFocusChange(true)
    }

    func controlTextDidEndEditing(_: Notification) {
      parent.onFocusChange(false)
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      let value = field.stringValue
      if parent.text != value {
        parent.text = value
      }
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
      if selector == #selector(NSResponder.cancelOperation(_:)) {
        parent.onEscape()
        return true
      }
      return false
    }
  }
}

/// Compact search results for open local terminal tabs so typing a tab or conversation title jumps straight to it.
struct SidebarSearchOpenTabsSection: View {
  let workspace: Workspace
  let matches: [SidebarSearchMatcher.OpenTabMatch]
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if !matches.isEmpty {
      Section("Open Tabs") {
        ForEach(matches) { match in
          Button {
            workspace.openLocalTab(match.shell)
          } label: {
            HStack(spacing: 7) {
              tabMark(for: match.agentMark)
              VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: match.title)
                  .font(.callout)
                  .lineLimit(1)
                Text(verbatim: match.folderName)
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .selectionDisabled()
          .accessibilityIdentifier("sidebar.search.openTab." + match.shell.id.uuidString)
        }
      }
    }
  }

  @ViewBuilder
  private func tabMark(for mark: AgentIdentity.Mark?) -> some View {
    if let mark, let image = workspace.installedMark(mark) ?? SidebarAgentMark.image(mark, scheme: colorScheme) {
      Image(decorative: image, scale: 1)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: 14, height: 14)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    } else {
      Image(systemName: "terminal")
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(width: 14, height: 14)
    }
  }
}

/// Compact search results for recent on-disk past sessions across Claude, Codex, Gemini, OpenCode, and Pi.
struct SidebarSearchPastSessionsSection: View {
  let workspace: Workspace
  let matches: [ResumableConversation]
  let loading: Bool
  var onOpenFullSearch: (() -> Void)?
  var onResumeError: ((String) -> Void)?
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if loading || !matches.isEmpty {
      Section("Past Sessions") {
        if loading, matches.isEmpty {
          HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Scanning past sessions…")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .selectionDisabled()
        } else {
          ForEach(matches) { item in
            pastSessionRow(item)
          }
        }
        if let onOpenFullSearch {
          Button {
            onOpenFullSearch()
          } label: {
            Label("Search Full Transcripts…", systemImage: "text.magnifyingglass")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .selectionDisabled()
          .accessibilityIdentifier("sidebar.search.fullText")
        }
      }
    }
  }

  private func pastSessionRow(_ item: ResumableConversation) -> some View {
    Button {
      if let error = ResumeConversationLauncher.resume(item, in: workspace) {
        onResumeError?(error)
      }
    } label: {
      HStack(spacing: 7) {
        agentIcon(for: item.agent)
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: item.title)
            .font(.callout)
            .lineLimit(1)
          HStack(spacing: 4) {
            Text(verbatim: item.folderName)
            Text("·")
            Text(item.updatedAt, style: .relative)
          }
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Resume \(item.agent.displayName) session in \(item.folder)")
    .selectionDisabled()
    .accessibilityIdentifier("sidebar.search.pastSession." + item.id)
  }

  @ViewBuilder
  private func agentIcon(for agent: ResumableAgent) -> some View {
    let installed = workspace.installedMark(agent.mark)
    if let image = installed ?? SidebarAgentMark.image(agent.mark, scheme: colorScheme) {
      Image(decorative: image, scale: 1)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: 14, height: 14)
        .clipShape(RoundedRectangle(cornerRadius: installed != nil ? 3 : 0, style: .continuous))
    } else {
      Image(systemName: "clock.arrow.circlepath")
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(width: 14, height: 14)
    }
  }
}

/// Minimalist empty state shown when a sidebar search query matches no repos, open tabs, or past sessions.
struct SidebarSearchEmptyState: View {
  let query: String
  let onClear: () -> Void
  var onOpenFullSearch: (() -> Void)?

  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.title3)
        .foregroundStyle(.secondary)
      Text("No matches for \"\(query)\"")
        .font(.subheadline.weight(.semibold))
        .multilineTextAlignment(.center)
      HStack(spacing: 8) {
        Button("Clear Search", action: onClear)
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("sidebar.search.emptyClear")
        if let onOpenFullSearch {
          Button("Full Transcripts…", action: onOpenFullSearch)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("sidebar.search.emptyFullText")
        }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 18)
    .padding(.horizontal, 12)
    .listRowBackground(Color.clear)
    .listRowSeparator(.hidden)
    .selectionDisabled()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar.search.empty")
  }
}

/// Top-bar native button opening multi-session broadcast (`Message Agents…`), freeing bottom sidebar space.
struct FocusedBroadcastToolbarButton: View {
  let workspace: Workspace
  let active: Bool
  let action: () -> Void

  var body: some View {
    let offers = WorkspaceBroadcast.offers(in: workspace)
    Button("Message Agents…", systemImage: "bubble.left.and.bubble.right", action: action)
      .disabled(!active && offers.isEmpty)
      .help(
        active
          ? "Close Message Agents"
          : (offers.isEmpty
            ? BroadcastSidebarAction.unavailableHint
            : "Message \(offers.count) verified \(offers.count == 1 ? "agent session" : "agent sessions")…")
      )
      .accessibilityIdentifier("workspace.selectBroadcast")
  }
}
