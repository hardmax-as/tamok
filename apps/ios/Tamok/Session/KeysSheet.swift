import SwiftUI
import TamokClient
import TamokProtocol

/// The keys sheet (TAM-33): terminal keys for menus and prompts the composer cannot reach. Each tap sends
/// one key to the session; nothing is sent otherwise. Sticky Ctrl latches for one letter: the grid turns
/// into A–Z, and the letter tapped is sent as Ctrl + letter. Paste sends the clipboard without Enter
/// through the system paste button, so iOS shows no paste prompt.
struct KeysSheet: View {
  @Bindable var model: SessionDetailModel
  let target: KeySheetTarget

  static let keys: [TerminalKey] = [
    .escape, .ctrlC, .backspace, .tab, .shiftTab, .enter,
    .left, .up, .down, .right, .yes, .no,
  ] + TerminalKey.digits

  private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header
      if let error = model.errorMessage {
        Label {
          Text(verbatim: error)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(Palette.needsYou)
        }
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.ink)
        .accessibilityIdentifier("keys-error")
      }
      LazyVGrid(columns: columns, spacing: 8) {
        if model.ctrlLatched {
          ForEach(TerminalKey.controlKeys, id: \.self) { key in
            keyButton(key) {
              if let letter = key.controlLetter {
                Task { await model.sendControl(letter, to: target) }
              }
            }
          }
        } else {
          ForEach(Self.keys, id: \.self) { key in
            keyButton(key) { Task { await model.sendKey(key, to: target) } }
          }
        }
      }
      HStack(spacing: 8) {
        PasteButton(payloadType: String.self) { strings in
          Task { @MainActor in await model.paste(strings, to: target) }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .tint(Palette.ink)
        .disabled(model.currentKeyTarget != target || model.ctrlLatched)
        .accessibilityIdentifier("key-paste")
        Spacer(minLength: 0)
        Button {
          model.toggleCtrl()
        } label: {
          Label("Ctrl", systemImage: "control")
            .font(.hanken(.subheadline, weight: .semibold))
            .foregroundStyle(model.ctrlLatched ? Palette.onInk : Palette.ink)
            .padding(.horizontal, 18)
            .frame(height: 44)
            .background(model.ctrlLatched ? Palette.ink : Palette.card, in: .capsule)
            .overlay(Capsule().strokeBorder(Palette.controlBorder, lineWidth: model.ctrlLatched ? 0 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("key-ctrl")
        .accessibilityValue(model.ctrlLatched ? "On" : "Off")
        .accessibilityHint("The next letter you tap is sent with Control")
      }
      .disabled(model.currentKeyTarget != target)
      Text("Each key goes to the agent's terminal when you tap it.")
        .font(.hanken(.caption))
        .foregroundStyle(Palette.inkSecondary)
    }
    .padding(.horizontal, 20)
    .padding(.top, 24)
    .padding(.bottom, 12)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Palette.page)
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .sensoryFeedback(.selection, trigger: model.lastSentKey)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("keys-sheet")
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(model.ctrlLatched ? "Ctrl + a letter" : "Keys")
        .font(.hanken(.title3, weight: .bold))
        .foregroundStyle(Palette.ink)
      Spacer(minLength: 8)
      if let sent = model.lastSentKey {
        Text(verbatim: sent)
          .font(.hanken(.footnote, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("keys-status")
      }
    }
  }

  private func keyButton(_ key: TerminalKey, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(verbatim: KeyLabels.title(for: key))
        .font(.mono(.callout, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Palette.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.controlBorder, lineWidth: 1))
        .contentShape(.rect(cornerRadius: 10))
    }
    .buttonStyle(KeyCapPressStyle())
    .disabled(model.currentKeyTarget != target)
    .accessibilityLabel(KeyLabels.label(for: key))
    .accessibilityIdentifier("key-\(key.rawValue)")
  }
}

/// A key cap dims while pressed.
private struct KeyCapPressStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
  }
}

/// What a key looks like on its cap and what VoiceOver says. Digits, y and n are their own labels.
enum KeyLabels {
  private static let titles: [TerminalKey: String] = [
    .enter: "⏎", .escape: "Esc", .tab: "Tab", .shiftTab: "⇧Tab", .up: "↑", .down: "↓", .left: "←",
    .right: "→", .backspace: "⌫",
  ]

  private static let labels: [TerminalKey: String] = [
    .enter: "Return", .escape: "Escape", .tab: "Tab", .shiftTab: "Shift Tab", .up: "Up arrow",
    .down: "Down arrow", .left: "Left arrow", .right: "Right arrow", .backspace: "Backspace",
  ]

  static func title(for key: TerminalKey) -> String {
    if let letter = key.controlLetter {
      return "⌃" + letter.uppercased()
    }
    return titles[key] ?? key.rawValue
  }

  static func label(for key: TerminalKey) -> String {
    if let letter = key.controlLetter {
      return "Control " + letter.uppercased()
    }
    return labels[key] ?? key.rawValue
  }
}
