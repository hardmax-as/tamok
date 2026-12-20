import SwiftUI

/// Interactive Appearance picker shared by Mac Workspace Settings (`⌘,`) and First-Run Onboarding (`TAM-266`).
/// All preview thumbnails render from `WorkspaceGlassTextureCache` (static cached textures, 0-fps idle).
struct WorkspaceAppearancePicker: View {
  @Environment(\.colorScheme) private var colorScheme
  @Bindable var appearance: WorkspaceAppearanceStore
  var toolbarSettings: ToolbarCustomizationSettings = .shared
  var showsToolbarCustomization = true

  var body: some View {
    let activeBackdrop = appearance.resolvedBackdrop(for: colorScheme)
    VStack(alignment: .leading, spacing: 18) {
      section(title: "Backdrop", caption: "Choose the atmosphere behind the glass chrome.") {
        VStack(alignment: .leading, spacing: 8) {
          LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(WorkspaceBackdropSelection.allCases) { option in
              BackdropCard(
                selection: option,
                systemDarkBackdrop: appearance.systemDarkBackdrop.backdrop,
                style: appearance.glassStyle,
                selected: appearance.backdropSelection == option
              ) {
                appearance.backdropSelection = option
              }
            }
          }
          if appearance.followsSystemAppearance {
            HStack(spacing: 10) {
              Text("System Dark Style")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
              Picker("System Dark Style", selection: $appearance.systemDarkBackdrop) {
                ForEach(WorkspaceSystemDarkBackdrop.allCases) { option in
                  Text(verbatim: option.title).tag(option)
                }
              }
              .pickerStyle(.segmented)
              .labelsHidden()
              .frame(maxWidth: 220, alignment: .leading)
              .accessibilityIdentifier("workspace.appearance.systemDarkBackdrop")
            }
            .padding(.top, 2)
          }
        }
      }
      section(
        title: "Liquid Glass Style",
        caption: "Static offscreen-rendered glass surfaces with zero idle GPU cost."
      ) {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
          ForEach(WorkspaceGlassStyle.allCases) { option in
            GlassStyleCard(
              backdrop: activeBackdrop,
              style: option,
              selected: appearance.glassStyle == option
            ) {
              appearance.glassStyle = option
            }
          }
        }
      }
      section(
        title: "Terminal Contrast",
        caption: "Boost low-contrast terminal text against the active backdrop without altering pixel art."
      ) {
        Picker("Terminal Contrast", selection: $appearance.terminalContrast) {
          ForEach(TerminalContrastLevel.allCases) { level in
            Text(level.title).tag(level)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 320, alignment: .leading)
        .accessibilityIdentifier("workspace.appearance.terminalContrast")
      }
      if showsToolbarCustomization {
        section(
          title: "Terminal Text Size",
          caption: "Use ⌘+, ⌘−, and ⌘0 anytime to resize terminals and agent readers."
        ) {
          TerminalTextSizeControls(appearance: appearance)
        }
        section(
          title: "Sidebar Folders",
          caption: "Choose the icon style for plain folders in the sidebar."
        ) {
          HStack(spacing: 8) {
            ForEach(SidebarFolderIconStyle.allCases) { style in
              let selected = appearance.folderIconStyle == style
              Button {
                appearance.folderIconStyle = style
              } label: {
                HStack(spacing: 6) {
                  SidebarFolderMark(style: style, size: 15)
                  Text(verbatim: style.title).font(.caption.weight(.medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(appearanceCardBackground(selected: selected))
                .overlay(appearanceCardBorder(selected: selected))
              }
              .buttonStyle(.plain)
              .accessibilityLabel("\(style.title) folder icons")
              .accessibilityValue(selected ? "Selected" : "Not selected")
              .accessibilityAddTraits(selected ? [.isSelected] : [])
              .accessibilityIdentifier("workspace.appearance.folderIcon.\(style.rawValue)")
            }
          }
        }
        ToolbarCustomizationSection(settings: toolbarSettings)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.appearance.picker")
  }

  private func section(
    title: String,
    caption: String,
    @ViewBuilder content: () -> some View
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
        Text(caption).font(.caption).foregroundStyle(.secondary)
      }
      content()
    }
  }
}

private struct BackdropCard: View {
  let selection: WorkspaceBackdropSelection
  let systemDarkBackdrop: WorkspaceBackdrop
  let style: WorkspaceGlassStyle
  let selected: Bool
  let select: () -> Void

  var body: some View {
    Button(action: select) {
      VStack(alignment: .leading, spacing: 6) {
        preview
          .frame(height: 54)
        HStack(spacing: 4) {
          Text(selection.title).font(.subheadline.weight(.semibold)).lineLimit(1)
          if selection.isDefault {
            AppearanceDefaultBadge()
          }
        }
        Text(selection.subtitle)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(appearanceCardBackground(selected: selected))
      .overlay(appearanceCardBorder(selected: selected))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(selection.title) backdrop")
    .accessibilityValue(selected ? "Selected" : "Not selected")
    .accessibilityAddTraits(selected ? [.isSelected] : [])
    .accessibilityIdentifier("workspace.appearance.backdrop.\(selection.rawValue)")
  }

  @ViewBuilder
  private var preview: some View {
    switch selection {
    case .tamokdalen: AppearanceThumbnail(backdrop: .tamokdalen, style: style)
    case .dark: AppearanceThumbnail(backdrop: .dark, style: style)
    case .light: AppearanceThumbnail(backdrop: .light, style: style)
    case .system: SystemBackdropThumbnail(darkBackdrop: systemDarkBackdrop, style: style)
    }
  }
}

private struct GlassStyleCard: View {
  let backdrop: WorkspaceBackdrop
  let style: WorkspaceGlassStyle
  let selected: Bool
  let select: () -> Void

  var body: some View {
    Button(action: select) {
      VStack(alignment: .leading, spacing: 6) {
        AppearanceThumbnail(backdrop: backdrop, style: style)
          .frame(height: 46)
        HStack(spacing: 4) {
          Text(style.title).font(.caption.weight(.semibold)).lineLimit(1)
          if style.isDefault {
            AppearanceDefaultBadge()
          }
        }
        Text(style.subtitle)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(appearanceCardBackground(selected: selected))
      .overlay(appearanceCardBorder(selected: selected))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(style.title) glass style")
    .accessibilityValue(selected ? "Selected" : "Not selected")
    .accessibilityAddTraits(selected ? [.isSelected] : [])
    .accessibilityIdentifier("workspace.appearance.style.\(style.rawValue)")
  }
}

private struct ToolbarCustomizationSection: View {
  @Bindable var settings: ToolbarCustomizationSettings

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Toolbar & Sidebar").font(.headline)
        Text("Show or hide repository stats, quick agent launchers, and sidebar filters.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 6) {
        Toggle("Show Repo Stats in Toolbar", isOn: $settings.showRepoStats)
          .accessibilityIdentifier("workspace.appearance.showRepoStats")
        Toggle("Show Quick Agent Launchers in Toolbar", isOn: $settings.showQuickAgentLaunchers)
          .accessibilityIdentifier("workspace.appearance.showQuickAgentLaunchers")
        if settings.showQuickAgentLaunchers {
          agentVisibilityRow
        }
        Toggle("Show Worktree Filter in Sidebar", isOn: $settings.showSidebarWorktreeFilter)
          .accessibilityIdentifier("workspace.appearance.showSidebarWorktreeFilter")
        Toggle("Show Message Agents in Toolbar", isOn: $settings.showBroadcastButton)
          .accessibilityIdentifier("workspace.appearance.showBroadcastButton")
      }
      .toggleStyle(.checkbox)
      .font(.callout)
    }
  }

  private var agentVisibilityRow: some View {
    HStack(spacing: 6) {
      ForEach(QuickAgentKind.allCases) { kind in
        let visible = settings.isAgentVisible(kind)
        Button {
          settings.setAgentVisible(kind, visible: !visible)
        } label: {
          HStack(spacing: 4) {
            SidebarAgentMark(
              mark: kind.mark,
              installed: LocalInstalledAgentMarks.shared.image(for: kind.mark),
              size: 13
            )
            Text(verbatim: kind.shortName).font(.caption.weight(.medium))
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .foregroundStyle(visible ? .primary : .secondary)
          .background(
            visible ? WorkspaceChrome.selection.opacity(0.14) : Color.primary.opacity(0.03),
            in: Capsule()
          )
          .overlay(
            Capsule().stroke(
              visible ? WorkspaceChrome.selection.opacity(0.45) : Color.primary.opacity(0.10),
              lineWidth: 1
            )
          )
          .opacity(visible ? 1 : 0.65)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind.displayName) quick launcher")
        .accessibilityValue(visible ? "Shown" : "Hidden")
        .accessibilityIdentifier("workspace.appearance.quickAgent.\(kind.rawValue)")
      }
    }
    .padding(.leading, 20)
    .padding(.vertical, 2)
    .task {
      LocalInstalledAgentMarks.shared.loadIfNeeded()
    }
  }
}

private struct TerminalTextSizeControls: View {
  @Bindable var appearance: WorkspaceAppearanceStore

  var body: some View {
    HStack(spacing: 10) {
      Button {
        appearance.decreaseTerminalFontSize()
      } label: {
        Image(systemName: "minus")
          .frame(width: 24, height: 22)
      }
      .buttonStyle(.bordered)
      .disabled(!appearance.canDecreaseTerminalFontSize)
      .help("Make Text Smaller (⌘−)")
      .accessibilityLabel("Make Text Smaller")
      .accessibilityIdentifier("workspace.appearance.terminalFontSize.decrease")

      Text(verbatim: "\(Int(appearance.terminalFontSize)) pt")
        .font(.system(.callout, design: .monospaced).weight(.medium))
        .monospacedDigit()
        .frame(minWidth: 46, alignment: .center)
        .accessibilityLabel("Terminal text size")
        .accessibilityValue("\(Int(appearance.terminalFontSize)) points")
        .accessibilityIdentifier("workspace.appearance.terminalFontSize.value")

      Button {
        appearance.increaseTerminalFontSize()
      } label: {
        Image(systemName: "plus")
          .frame(width: 24, height: 22)
      }
      .buttonStyle(.bordered)
      .disabled(!appearance.canIncreaseTerminalFontSize)
      .help("Make Text Bigger (⌘+)")
      .accessibilityLabel("Make Text Bigger")
      .accessibilityIdentifier("workspace.appearance.terminalFontSize.increase")

      if !appearance.isDefaultTerminalFontSize {
        Button("Actual Size") {
          appearance.resetTerminalFontSize()
        }
        .buttonStyle(.borderless)
        .font(.caption.weight(.medium))
        .help("Reset to \(Int(WorkspaceAppearanceStore.defaultTerminalFontSize)) pt (⌘0)")
        .accessibilityIdentifier("workspace.appearance.terminalFontSize.reset")
      }
    }
  }
}
