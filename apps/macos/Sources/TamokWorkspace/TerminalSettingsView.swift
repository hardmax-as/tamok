import SwiftUI

/// Dedicated Settings › Terminal tab for typography, cursor, Option-as-Meta, scrollback, copy, and gestures.
struct TerminalSettingsView: View {
  @Bindable var appearance: WorkspaceAppearanceStore
  @Bindable var preferences: TerminalPreferencesStore
  @State private var installedFonts: [String] = []

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          typographySection
          Divider()
          cursorSection
          Divider()
          keyboardSection
          Divider()
          scrollbackAndCopySection
          Divider()
          gesturesSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
      }
      Divider()
      HStack {
        Spacer()
        Button("Reset to Default") {
          preferences.resetDefaults()
          appearance.resetTerminalFontSize()
        }
        .disabled(preferences.isDefault && appearance.isDefaultTerminalFontSize)
        .accessibilityIdentifier("workspace.terminalSettings.reset")
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
    }
    .task {
      if installedFonts.isEmpty {
        installedFonts = TerminalFontCatalog.installedMonospaceFamilies()
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.terminalSettings")
  }

  private var typographySection: some View {
    VStack(alignment: .leading, spacing: 10) {
      sectionHeader(
        title: "Typography",
        caption: "Applied live to all local terminals, agent sessions, and remote interactive panes."
      )
      Picker("Font Family", selection: $preferences.fontFamily) {
        Text(TerminalFontCatalog.systemDefaultLabel).tag("")
        if !installedFonts.isEmpty {
          Divider()
          ForEach(installedFonts, id: \.self) { family in
            Text(verbatim: family).tag(family)
          }
        }
      }
      .frame(maxWidth: 320, alignment: .leading)
      .accessibilityIdentifier("workspace.terminalSettings.fontFamily")

      HStack(spacing: 10) {
        Text("Text Size")
          .font(.callout)
        Button {
          appearance.decreaseTerminalFontSize()
        } label: {
          Image(systemName: "minus").frame(width: 24, height: 22)
        }
        .buttonStyle(.bordered)
        .disabled(!appearance.canDecreaseTerminalFontSize)
        .help("Make Text Smaller (⌘−)")

        Text(verbatim: "\(Int(appearance.terminalFontSize)) pt")
          .font(.system(.callout, design: .monospaced).weight(.medium))
          .monospacedDigit()
          .frame(minWidth: 46, alignment: .center)

        Button {
          appearance.increaseTerminalFontSize()
        } label: {
          Image(systemName: "plus").frame(width: 24, height: 22)
        }
        .buttonStyle(.bordered)
        .disabled(!appearance.canIncreaseTerminalFontSize)
        .help("Make Text Bigger (⌘+)")

        if !appearance.isDefaultTerminalFontSize {
          Button("Actual Size") { appearance.resetTerminalFontSize() }
            .buttonStyle(.borderless)
            .font(.caption.weight(.medium))
        }
      }

      Text(verbatim: "tamok$ claude --resume  # 0123456789 -> != []{}")
        .font(Font(TerminalFontCatalog.resolveFont(family: preferences.fontFamily, size: appearance.terminalFontSize)))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
  }

  private var cursorSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      sectionHeader(
        title: "Cursor",
        caption: "Choose the default cursor shape and blink behavior."
      )
      Picker("Cursor Shape", selection: $preferences.cursorShape) {
        ForEach(TerminalCursorShape.allCases) { shape in
          Text(verbatim: shape.title).tag(shape)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 280, alignment: .leading)
      .accessibilityIdentifier("workspace.terminalSettings.cursorShape")

      Toggle("Blink Cursor", isOn: $preferences.cursorBlink)
        .toggleStyle(.checkbox)
        .font(.callout)
        .accessibilityIdentifier("workspace.terminalSettings.cursorBlink")
    }
  }

  private var keyboardSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionHeader(
        title: "Option as Meta Key",
        caption: "Choose Left Option to send Meta (ESC) shortcuts while keeping Right Option for | @ [ ] { } ~."
      )
      Picker("Option as Meta", selection: $preferences.optionAsMeta) {
        ForEach(TerminalOptionAsMeta.allCases) { mode in
          Text(verbatim: mode.title).tag(mode)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 360, alignment: .leading)
      .accessibilityIdentifier("workspace.terminalSettings.optionAsMeta")
    }
  }

  private var scrollbackAndCopySection: some View {
    VStack(alignment: .leading, spacing: 10) {
      sectionHeader(
        title: "Scrollback & Selection",
        caption: "Configure how much terminal history is kept in memory and how selections copy."
      )
      Picker("Scrollback Lines", selection: $preferences.scrollbackLines) {
        ForEach(TerminalPreferencesStore.scrollbackPresets, id: \.self) { count in
          Text(verbatim: "\(count.formatted()) lines").tag(count)
        }
      }
      .frame(maxWidth: 260, alignment: .leading)
      .accessibilityIdentifier("workspace.terminalSettings.scrollbackLines")

      Toggle("Copy text automatically on select", isOn: $preferences.copyOnSelect)
        .toggleStyle(.checkbox)
        .font(.callout)
        .accessibilityIdentifier("workspace.terminalSettings.copyOnSelect")

      Toggle("Trim trailing whitespace when copying", isOn: $preferences.trimTrailingWhitespaceOnCopy)
        .toggleStyle(.checkbox)
        .font(.callout)
        .accessibilityIdentifier("workspace.terminalSettings.trimTrailingWhitespace")
    }
  }

  private var gesturesSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionHeader(
        title: "Trackpad Gestures",
        caption: "Opt-in gesture controls so accidental trackpad movements never resize your terminal."
      )
      Toggle("Pinch to zoom terminal text size", isOn: $preferences.pinchToZoom)
        .toggleStyle(.checkbox)
        .font(.callout)
        .accessibilityIdentifier("workspace.terminalSettings.pinchToZoom")
    }
  }

  private func sectionHeader(title: String, caption: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).font(.headline)
      Text(caption)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
