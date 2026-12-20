import AppKit
import SwiftUI

/// Identifies the repository or folder currently being customized in `RepositoryAppearanceSheet`.
struct RepositoryAppearanceTarget: Identifiable, Equatable {
  let path: String
  let defaultTitle: String

  var id: String {
    path
  }
}

/// Sheet for overriding a repository or folder's sidebar display title and tint swatch (TAM-278).
struct RepositoryAppearanceSheet: View {
  @Environment(\.dismiss) private var dismiss
  let target: RepositoryAppearanceTarget
  let store: WorkspaceRepositoryPreferencesStore

  @State private var titleDraft: String
  @State private var selectedHex: String?
  @State private var customColor: Color

  init(target: RepositoryAppearanceTarget, store: WorkspaceRepositoryPreferencesStore) {
    self.target = target
    self.store = store
    let current = store.appearance(for: target.path)
    _titleDraft = State(initialValue: current.customTitle ?? target.defaultTitle)
    _selectedHex = State(initialValue: current.tintHex)
    _customColor = State(initialValue: current.tintColor ?? Color(red: 0.04, green: 0.52, blue: 1.0))
  }

  private var isCustomized: Bool {
    let trimmed = RepositoryAppearance.sanitizeTitle(titleDraft)
    let hasCustomTitle = trimmed != nil && trimmed != target.defaultTitle
    let hasStored = !store.appearance(for: target.path).isEmpty
    return hasCustomTitle || selectedHex != nil || hasStored
  }

  private var effectiveTitle: String {
    RepositoryAppearance.sanitizeTitle(titleDraft) ?? target.defaultTitle
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Customize Appearance")
          .font(.title2.weight(.semibold))
        Text(verbatim: "Override the sidebar title and tint for \(target.defaultTitle).")
          .font(.callout)
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("Title").font(.headline)
        TextField("Sidebar title", text: $titleDraft, prompt: Text(verbatim: target.defaultTitle))
          .textFieldStyle(.roundedBorder)
          .accessibilityIdentifier("appearance.title")
        Text("Clear the field to restore the default name.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      colorSection
      previewSection
      actionRow
    }
    .padding(24)
    .frame(width: 440)
  }

  private var colorSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Color").font(.headline)
      HStack(spacing: 10) {
        noneSwatchButton
        ForEach(RepositoryTintSwatch.presets) { swatch in
          presetSwatchButton(swatch)
        }
        Spacer(minLength: 4)
        ColorPicker(
          "Custom color",
          selection: Binding(
            get: { customColor },
            set: { next in
              customColor = next
              if let hex = RepositoryAppearance.hex(from: NSColor(next)) {
                selectedHex = hex
              }
            }
          ),
          supportsOpacity: false
        )
        .labelsHidden()
        .help("Choose custom tint color")
        .accessibilityLabel("Custom tint color")
      }
    }
  }

  private var noneSwatchButton: some View {
    let isSelected = selectedHex == nil
    return Button {
      selectedHex = nil
    } label: {
      ZStack {
        Circle()
          .strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1.5)
          .frame(width: 22, height: 22)
        Image(systemName: "line.diagonal")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.secondary)
      }
      .padding(2)
      .overlay {
        if isSelected {
          Circle().stroke(Color.primary, lineWidth: 1.5)
        }
      }
    }
    .buttonStyle(.plain)
    .help("No tint")
    .accessibilityLabel("None")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private func presetSwatchButton(_ swatch: RepositoryTintSwatch) -> some View {
    let isSelected = selectedHex == swatch.hex
    return Button {
      selectedHex = swatch.hex
      customColor = swatch.color
    } label: {
      Circle()
        .fill(swatch.color)
        .frame(width: 22, height: 22)
        .padding(2)
        .overlay {
          if isSelected {
            Circle().stroke(Color.primary, lineWidth: 1.5)
          }
        }
    }
    .buttonStyle(.plain)
    .help(swatch.name)
    .accessibilityLabel(swatch.name)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private var previewSection: some View {
    HStack(spacing: 8) {
      Text("Preview")
        .font(.caption)
        .foregroundStyle(.secondary)
      Spacer()
      HStack(spacing: 6) {
        if let hex = selectedHex, let color = RepositoryAppearance(tintHex: hex).tintColor {
          Circle().fill(color).frame(width: 8, height: 8)
        }
        Text(verbatim: effectiveTitle)
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
  }

  private var actionRow: some View {
    HStack {
      if isCustomized {
        Button("Reset") {
          titleDraft = target.defaultTitle
          selectedHex = nil
          store.reset(for: target.path)
        }
        .accessibilityIdentifier("appearance.reset")
      }
      Spacer()
      Button("Cancel") { dismiss() }
        .keyboardShortcut(.cancelAction)
      Button("Save") {
        let sanitized = RepositoryAppearance.sanitizeTitle(titleDraft)
        let customTitle = (sanitized == target.defaultTitle) ? nil : sanitized
        store.setAppearance(RepositoryAppearance(customTitle: customTitle, tintHex: selectedHex), for: target.path)
        dismiss()
      }
      .keyboardShortcut(.defaultAction)
      .accessibilityIdentifier("appearance.save")
    }
  }
}
