import SwiftUI

struct SendPreview: View {
  let text: String
  let canInterrupt: Bool
  @State private var expanded = false

  var body: some View {
    Button {
      expanded = true
    } label: {
      HStack {
        Image(systemName: "text.magnifyingglass")
        Text(verbatim: Self.visible(String(text.prefix(100))).replacingOccurrences(of: "\n", with: " "))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text("then Enter")
        Image(systemName: "chevron.up")
      }
      .font(.hanken(.caption, weight: .medium))
      .foregroundStyle(Palette.inkSecondary)
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Preview outgoing text")
    .accessibilityHint("Shows the text that Send pastes before pressing Enter")
    .accessibilityIdentifier("composer-preview")
    .sheet(isPresented: $expanded) {
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            Text(canInterrupt ? "Send pastes the text and presses Enter. Stop interrupts the agent first." :
              "Send pastes the text and presses Enter.")
            Text(verbatim: Self.visible(text))
              .font(.mono(.body))
              .accessibilityIdentifier("composer-preview-text")
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
        }
        .navigationTitle("Send preview")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { expanded = false }
              .accessibilityIdentifier("composer-preview-done")
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
  }

  static func needsPreview(_ text: String) -> Bool {
    text.unicodeScalars.contains(where: isSpecial)
  }

  private static func isSpecial(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
  }

  static func visible(_ text: String) -> String {
    text.unicodeScalars.map { scalar in
      switch scalar {
      case "\t": "⇥"
      case "\n": "⏎\n"
      case "\r": "␍"
      case "\u{1B}": "␛"
      default:
        if isSpecial(scalar) {
          String(format: "U+%04X", scalar.value)
        } else {
          String(scalar)
        }
      }
    }.joined()
  }
}
